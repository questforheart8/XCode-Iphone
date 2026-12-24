// Hand-written declarations for the few UIKit calls the proof app makes.
// Nothing here is copied from Apple's SDK.
#pragma once
typedef double CGFloat;
typedef struct { CGFloat x, y; } CGPoint;
typedef struct { CGFloat width, height; } CGSize;
typedef struct { CGPoint origin; CGSize size; } CGRect;
typedef signed long NSInteger;
typedef unsigned long NSUInteger;
#pragma clang assume_nonnull begin
__attribute__((objc_root_class)) @interface NSObject
+ (instancetype)alloc;
- (instancetype)init;
@end
@interface NSString : NSObject
+ (nullable instancetype)stringWithUTF8String:(const char *)s;
@end
@interface UIColor : NSObject
+ (UIColor *)colorWithRed:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b alpha:(CGFloat)a;
@property(class, nonatomic, readonly) UIColor *systemBackgroundColor;
@end
@interface UIFont : NSObject
+ (UIFont *)systemFontOfSize:(CGFloat)s;
@end
@interface UIScreen : NSObject
@property(class, nonatomic, readonly) UIScreen *mainScreen;
@property(nonatomic, readonly) CGRect bounds;
@end
@interface UIResponder : NSObject
@end
@interface UIView : UIResponder
- (instancetype)initWithFrame:(CGRect)frame;
@property(nonatomic) CGRect frame;
@property(nonatomic) CGRect bounds;
@property(nonatomic, copy, nullable) UIColor *backgroundColor;
- (void)addSubview:(UIView *)view;
@end
@interface UILabel : UIView
@property(nonatomic, copy, nullable) NSString *text;
@property(nonatomic, strong) UIFont *font;
@property(nonatomic) NSInteger textAlignment;
@property(nonatomic) NSInteger numberOfLines;
@end
@interface UIControl : UIView
- (void)addTarget:(nullable id)t action:(const void *)a forControlEvents:(NSUInteger)e;
@end
@interface UIButton : UIControl
+ (instancetype)buttonWithType:(NSInteger)t;
- (void)setTitle:(nullable NSString *)t forState:(NSUInteger)s;
@end
@interface UIViewController : UIResponder
- (instancetype)init;
@property(nonatomic, strong) UIView *view;
- (void)viewDidLoad;
@end
@interface UIWindow : UIView
@property(nonatomic, strong, nullable) UIViewController *rootViewController;
- (void)makeKeyAndVisible;
@end
@interface UIApplication : UIResponder
@end
const void *sel_registerName(const char *name);
int UIApplicationMain(int argc, char *_Nullable *_Nullable argv, NSString *_Nullable principal, NSString *_Nullable delegate);
#pragma clang assume_nonnull end
