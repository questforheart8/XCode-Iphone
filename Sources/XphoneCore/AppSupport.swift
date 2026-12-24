import Foundation

/// C code added to an app for things that Apple's asset catalog file would do: Dark Mode versions of pictures, and the
/// accent colour. It declares what it needs itself, so it compiles without any SDK headers.
enum AppSupport {
    /// Goes at the end of the name of a picture's dark version.
    static let darkMark = "-xphone-dark"

    static func source(darkPictures: Bool, accent: AssetCatalog.Color?) -> String? {
        guard darkPictures || accent != nil else { return nil }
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
        if darkPictures {
            parts.append("""
            extern id class_getInstanceMethod(id, SEL);
            extern id method_setImplementation(id, id);
            static id (*find)(id, SEL, id);

            static id style(long value) {
                return CALL(id, long)(objc_getClass("UITraitCollection"), sel_registerName("traitCollectionWithUserInterfaceStyle:"), value);
            }
            /* Gives a picture that has a dark version both of them, as a catalog would. */
            static id findBoth(id owner, SEL name, id wanted) {
                id light = find(owner, name, wanted);
                if (!light || !wanted) return light;
                id dark = find(owner, name, CALL(id, id)(wanted, sel_registerName("stringByAppendingString:"), text("\(darkMark)")));
                if (!dark) return light;
                id both = CALL(id)(CALL(id)(CALL(id)(objc_getClass("UIImageAsset"), sel_registerName("alloc")), sel_registerName("init")), sel_registerName("autorelease"));
                SEL add = sel_registerName("registerImage:withTraitCollection:");
                CALL(void, id, id)(both, add, light, style(1));
                CALL(void, id, id)(both, add, dark, style(2));
                id now = CALL(id)(objc_getClass("UITraitCollection"), sel_registerName("currentTraitCollection"));
                id result = CALL(id, id)(both, sel_registerName("imageWithTraitCollection:"), now);
                return result ? result : light;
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
