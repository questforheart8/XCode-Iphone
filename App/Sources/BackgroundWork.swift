import BackgroundTasks
import Foundation

/// Lets long work go on after the person leaves the app, on iOS 26 and later. iOS shows how far it is and a way to stop
/// it. If iOS says no, for example after another app has changed Xphone's bundle ID, work goes on only while Xphone is open.
@MainActor
final class BackgroundWork {
    static let shared = BackgroundWork()

    private final class Job {
        let title: String, stop: (() -> Void)?
        var step = "Starting", isDone = false, part = 0.0, show: ((Job) -> Void)?, finish: ((Bool) -> Void)?
        init(_ title: String, _ stop: (() -> Void)?) { (self.title, self.stop) = (title, stop) }
    }

    private let identifier = (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first
    private var isRegistered = false, job: Job?

    /// Must be called once, while the app starts.
    func register() {
        guard #available(iOS 26, *), let identifier else { return }
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { BackgroundWork.shared.start(task) }
        }
    }

    func run<T>(_ title: String, stop: (() -> Void)?, _ work: () async throws -> T) async rethrows -> T {
        guard #available(iOS 26, *), isRegistered, job == nil, let identifier else { return try await work() }
        let job = Job(title, stop), request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: job.step)
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch { return try await work() }
        self.job = job
        let clock = Task {
            // Compiling one big module takes long without news, and iOS stops work that seems stuck.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                job.part += (0.95 - job.part) * 0.01
                job.show?(job)
            }
        }
        var isGood = false
        defer {
            clock.cancel()
            job.isDone = true
            job.finish?(isGood)
            self.job = nil
        }
        let result = try await work()
        isGood = true
        return result
    }

    /// Says what is happening now. Without a known part, each step counts as a tenth of what is left.
    func note(_ step: String?, part: Double? = nil) {
        guard let job else { return }
        if let step { job.step = step }
        job.part = max(job.part, min(part ?? job.part + (0.95 - job.part) * 0.1, 1))
        job.show?(job)
    }

    @available(iOS 26, *)
    private func start(_ task: BGTask) {
        guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
        // The work can be over before iOS gets here.
        guard let job, !job.isDone else { return task.setTaskCompleted(success: true) }
        task.progress.totalUnitCount = 1000
        job.show = { job in
            task.progress.completedUnitCount = Int64(job.part * 1000)
            task.updateTitle(job.title, subtitle: job.step)
        }
        job.finish = { isGood in
            if isGood { task.progress.completedUnitCount = 1000 }
            task.setTaskCompleted(success: isGood)
        }
        task.expirationHandler = {
            DispatchQueue.main.async {
                guard !job.isDone else { return }
                job.stop?()
                job.finish?(false)
                (job.show, job.finish) = (nil, nil)
            }
        }
        job.show?(job)
    }
}
