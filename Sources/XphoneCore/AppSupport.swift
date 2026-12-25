import Foundation

/// C code added to an app for things that Apple's asset catalog file would do: Dark Mode versions of pictures, pictures
/// that only give a shape, and the accent colour. It declares what it needs itself, so it compiles without any SDK headers.
enum AppSupport {
    /// Goes at the end of the name of a picture's dark version.
    static let darkMark = "-xphone-dark"

    /// What `if #available` calls. Xcode takes these two functions from clang's runtime library, which the SDK doesn't have.
    /// The linker leaves them out of apps that don't need them.
    static let versionCheck = """
    extern void *dlsym(void *, const char *);
    __attribute__((visibility("hidden"))) int __isPlatformVersionAtLeast(unsigned platform, unsigned major, unsigned minor, unsigned patch) {
        static _Bool (*check)(unsigned, const void *);
        if (!check) check = (_Bool (*)(unsigned, const void *))dlsym((void *)-2, "_availability_version_check");
        unsigned wanted[2] = { platform, (major & 0xffff) << 16 | (minor & 0xff) << 8 | (patch & 0xff) };
        return check && check(1, wanted);
    }
    __attribute__((visibility("hidden"))) int __isOSVersionAtLeast(int major, int minor, int patch) {
        return __isPlatformVersionAtLeast(2, (unsigned)major, (unsigned)minor, (unsigned)patch);
    }

    """

    static func source(darkPictures: Bool, templates: [String] = [], accent: AssetCatalog.Color?) -> String? {
        guard darkPictures || !templates.isEmpty || accent != nil else { return nil }
        var parts = ["""
        typedef void *id;
        typedef void *SEL;
        extern id objc_getClass(const char *);
        extern id objc_getMetaClass(const char *);
        extern SEL sel_registerName(const char *);
        extern id objc_msgSend(void);
        #define CALL(result, ...) ((result (*)(id, SEL, ##__VA_ARGS__))objc_msgSend)
        static id text(const char *value) {
            return CALL(id, const char *)(objc_getClass("NSString"), sel_registerName("stringWithUTF8String:"), value);
        }

        """]
        if darkPictures || !templates.isEmpty {
            parts.append("""
            extern id class_getInstanceMethod(id, SEL);
            extern id method_setImplementation(id, id);
            static id (*find)(id, SEL, id);

            /* Pictures that only give a shape take the colour of what they are in. */
            static id shaped(id picture, id name) {
                static const char *const names[] = { \(templates.map { AssetSymbols.quoted($0) + ", " }.joined())0 };
                const char *own = CALL(const char *)(name, sel_registerName("UTF8String"));
                for (int i = 0; own && names[i]; i++)
                    if (!__builtin_strcmp(own, names[i])) return CALL(id, long)(picture, sel_registerName("imageWithRenderingMode:"), 2);
                return picture;
            }
            static id style(long value) {
                return CALL(id, long)(objc_getClass("UITraitCollection"), sel_registerName("traitCollectionWithUserInterfaceStyle:"), value);
            }
            /* Gives a picture that has a dark version both of them, as a catalog would. */
            static id findBoth(id owner, SEL name, id wanted) {
                id light = find(owner, name, wanted);
                if (!light || !wanted) return light;
                id dark = find(owner, name, CALL(id, id)(wanted, sel_registerName("stringByAppendingString:"), text("\(darkMark)")));
                if (!dark) return shaped(light, wanted);
                id both = CALL(id)(CALL(id)(CALL(id)(objc_getClass("UIImageAsset"), sel_registerName("alloc")), sel_registerName("init")), sel_registerName("autorelease"));
                SEL add = sel_registerName("registerImage:withTraitCollection:");
                CALL(void, id, id)(both, add, light, style(1));
                CALL(void, id, id)(both, add, dark, style(2));
                id now = CALL(id)(objc_getClass("UITraitCollection"), sel_registerName("currentTraitCollection"));
                id result = CALL(id, id)(both, sel_registerName("imageWithTraitCollection:"), now);
                return shaped(result ? result : light, wanted);
            }
            __attribute__((constructor)) static void xphone_dark_pictures(void) {
                id method = class_getInstanceMethod(objc_getMetaClass("UIImage"), sel_registerName("imageNamed:"));
                if (method) find = (id (*)(id, SEL, id))method_setImplementation(method, (id)findBoth);
            }

            """)
        }
        if let accent {
            func make(_ shade: AssetCatalog.Color.Shade) -> String {
                "CALL(id, double, double, double, double)(objc_getClass(\"UIColor\"), sel_registerName(\"\(shade.isWide ? "colorWithDisplayP3Red" : "colorWithRed"):green:blue:alpha:\"), \(shade.red), \(shade.green), \(shade.blue), \(shade.alpha))"
            }
            parts.append("""
            /* Before the app makes its first window, so that every window gets the colour. */
            __attribute__((constructor)) static void xphone_accent_colour(void) {
                id center = CALL(id)(objc_getClass("NSNotificationCenter"), sel_registerName("defaultCenter"));
                CALL(id, id, id, id, void (^)(id))(center, sel_registerName("addObserverForName:object:queue:usingBlock:"),
                    text("UIApplicationDidFinishLaunchingNotification"), 0, 0, ^(id note) {
                    id colour = CALL(id, id (^)(id))(objc_getClass("UIColor"), sel_registerName("colorWithDynamicProvider:"), ^id(id traits) {
                        long style = CALL(long)(traits, sel_registerName("userInterfaceStyle"));
                        return style == 2 ? \(make(accent.dark ?? accent.light)) : \(make(accent.light));
                    });
                    id every = CALL(id)(objc_getClass("UIWindow"), sel_registerName("appearance"));
                    CALL(void, id)(every, sel_registerName("setTintColor:"), colour);
                });
            }

            """)
        }
        return parts.joined(separator: "\n")
    }
}
