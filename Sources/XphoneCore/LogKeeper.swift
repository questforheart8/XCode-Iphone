/// Code added to an app that should save its messages.
public enum LogKeeper {
    public static let fileName = "xphone-log.txt"
    /// The log of the run before, which is the interesting one after a crash.
    public static let previousFileName = "xphone-log-previous.txt"

    /// Runs before the app's own code. Declares what it needs itself, so it compiles without any SDK headers.
    static let source = """
    typedef struct __sFILE FILE;
    extern FILE *__stdoutp, *__stderrp;
    extern char *getenv(const char *);
    extern int snprintf(char *, unsigned long, const char *, ...);
    extern int mkdir(const char *, unsigned short);
    extern int rename(const char *, const char *);
    extern FILE *freopen(const char *, const char *, FILE *);
    extern int fileno(FILE *);
    extern int dup2(int, int);
    extern int setvbuf(FILE *, char *, int, unsigned long);

    __attribute__((constructor)) static void xphone_keep_log(void) {
        const char *home = getenv("HOME");
        char path[1024], previous[1024];
        if (!home) return;
        snprintf(path, sizeof path, "%s/Documents", home);
        mkdir(path, 0755);
        snprintf(path, sizeof path, "%s/Documents/\(fileName)", home);
        snprintf(previous, sizeof previous, "%s/Documents/\(previousFileName)", home);
        rename(path, previous);
        if (!freopen(path, "a", __stdoutp)) return;
        dup2(fileno(__stdoutp), fileno(__stderrp));
        setvbuf(__stdoutp, 0, 1, 0);
    }

    """
}
