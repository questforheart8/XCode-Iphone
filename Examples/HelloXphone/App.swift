import MiniUIKit

func ns(_ s: String) -> NSString? { s.withCString { NSString(utf8String: $0) } }

@objc(HelloViewController) final class HelloViewController: UIViewController {
    private var counter = Counter<Int>()
    private let label = UILabel(frame: UIScreen.main.bounds)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        label.text = ns(counter.summary)
        label.textAlignment = 1
        label.font = UIFont.systemFont(ofSize: 28)
        view.addSubview(label)
        let button = UIButton(type: 1)
        let screen = UIScreen.main.bounds
        button.frame = CGRect(origin: CGPoint(x: 0, y: screen.size.height * 0.65),
                              size: CGSize(width: screen.size.width, height: 60))
        button.setTitle(ns("Built by Xphone"), forState: 0)
        button.addTarget(self, action: sel_registerName("tapped"), forControlEvents: 1 << 6)
        view.addSubview(button)
    }

    @objc func tapped() {
        counter.add(counter.history.count + 1)
        label.text = ns(counter.summary)
    }
}

@objc(AppDelegate) final class AppDelegate: UIResponder {
    @objc var window: UIWindow?
    @objc(application:didFinishLaunchingWithOptions:)
    func application(_ app: UIApplication, launched options: AnyObject?) -> Int8 {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = HelloViewController()
        w.makeKeyAndVisible()
        window = w
        return 1  // YES
    }
}
