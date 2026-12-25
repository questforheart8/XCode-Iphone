import Foundation

// Plain numbers, so that a signal handler can read them without running any other code.
private var guardedThread: UInt = 0
private var guardedPipe: Int32 = -1

private func thisThread() -> UInt {
    #if canImport(Darwin)
    return UInt(bitPattern: pthread_self())
    #else
    return UInt(pthread_self())
    #endif
}

/// Whether the guard should stop this thread. While the compiler works, it also starts threads of its own, for example to
/// compile a module of the SDK. Only the app's main thread is never the compiler's.
private func isGuarded() -> Bool {
    guard guardedThread != 0 else { return false }
    #if canImport(Darwin)
    return pthread_main_np() == 0
    #else
    return guardedThread == thisThread()
    #endif
}

/// Reports what happened and then keeps the thread where it is for ever. Its memory is lost, but the app goes on.
private func park(_ code: Int32) {
    var code = code
    _ = write(guardedPipe, &code, 4)
    while true { pause() }
}

/// Runs the compiler so that its worst errors don't close the whole app.
///
/// The compiler was written as a program: at a serious error it ends its process, which here is Xphone itself. The guard
/// stops only the compiler's thread instead. The compiler can't be used again after that, because it was left halfway.
enum CrashGuard {
    enum Outcome: Equatable { case finished(Int32), stopped(signal: Int32) }
    private static let signals = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE]
    private static let atExit: Void = { atexit { if isGuarded() { park(0) } } }()

    /// Only one piece of work at a time.
    static func run(stack: Int, _ body: @escaping () -> Int32) -> Outcome {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return .finished(body()) }
        _ = atExit
        let pipe = ends
        guardedPipe = pipe[1]

        var old: [Int32: sigaction] = [:]
        for signal in signals {
            var now = sigaction()
            sigaction(signal, nil, &now)
            // LLD has its own way to recover, which goes first.
            guard isDefault(now) else { continue }
            old[signal] = now
            var new = sigaction()
            let handler: @convention(c) (Int32) -> Void = { signal in
                if isGuarded() { park(signal) }
                // Something else crashed. Without a handler, the same thing happens again and closes the app as usual.
                var plain = sigaction()
                sigaction(signal, &plain, nil)
                if signal == SIGABRT { raise(signal) }
            }
            #if canImport(Darwin)
            new.__sigaction_u.__sa_handler = handler
            #else
            new.__sigaction_handler.sa_handler = handler
            #endif
            new.sa_flags = Int32(SA_ONSTACK)
            sigaction(signal, &new, nil)
        }

        let thread = Thread {
            guardedThread = thisThread()
            // A handler needs room of its own when the thread ran out of stack.
            let size = 64 << 10, spare = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
            var place = stack_t(), none = stack_t()
            (place.ss_sp, place.ss_size, place.ss_flags) = (spare, numericCast(size), 0)
            sigaltstack(&place, nil)
            let code = body()
            guardedThread = 0
            none.ss_flags = Int32(SS_DISABLE)
            none.ss_size = numericCast(size)
            sigaltstack(&none, nil)
            spare.deallocate()
            // The guard reads two numbers after a normal end.
            var end: [Int32] = [-1, code]
            _ = write(pipe[1], &end, 8)
        }
        thread.stackSize = stack
        thread.start()

        func next() -> Int32 {
            var value: Int32 = 0
            while read(pipe[0], &value, 4) < 0, errno == EINTR {}
            return value
        }
        let first = next(), outcome = first == -1 ? Outcome.finished(next()) : .stopped(signal: first)
        for (signal, action) in old { var action = action; sigaction(signal, &action, nil) }
        guardedThread = 0
        if case .finished = outcome { pipe.forEach { close($0) } }
        return outcome
    }

    private static func isDefault(_ action: sigaction) -> Bool {
        #if canImport(Darwin)
        return action.__sigaction_u.__sa_handler == nil
        #else
        // Only for the tests: Swift on Linux has handlers of its own.
        return true
        #endif
    }
}
