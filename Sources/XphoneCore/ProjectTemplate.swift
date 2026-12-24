import Foundation

/// Makes new projects with a real Xcode project file, so they open in Xcode on a Mac too.
public enum ProjectTemplate: String, CaseIterable, Identifiable, Sendable {
    case swiftUI = "SwiftUI app"
    case uiKit = "UIKit app"
    public var id: String { rawValue }

    @discardableResult
    public func create(named name: String, bundleIdentifier: String, in projects: URL) throws -> URL {
        let module = Project.identifier(from: name)
        let folder = projects.appendingPathComponent(name)
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), module.contains(where: \.isLetter) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path) else { throw CocoaError(.fileWriteFileExists) }

        var files = [
            "\(name).xcodeproj/project.pbxproj": Self.projectFile(name, bundleIdentifier),
            "\(name)/Assets.xcassets/Contents.json": Self.catalogInfo,
            "\(name)/Assets.xcassets/AppIcon.appiconset/Contents.json": """
            {
              "images" : [ { "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" } ],
              "info" : { "author" : "xcode", "version" : 1 }
            }
            """,
        ]
        switch self {
        case .swiftUI:
            files["\(name)/\(module)App.swift"] = """
            import SwiftUI

            @main
            struct \(module)App: App {
                var body: some Scene {
                    WindowGroup {
                        ContentView()
                    }
                }
            }

            """
            files["\(name)/ContentView.swift"] = """
            import SwiftUI

            struct ContentView: View {
                @State private var taps = 0

                var body: some View {
                    VStack(spacing: 20) {
                        Text("Hello from \(module)")
                            .font(.title)
                        Button("Tapped \\(taps) times") { taps += 1 }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }
            }

            """
        case .uiKit:
            files["\(name)/AppDelegate.swift"] = """
            import UIKit

            @main
            class AppDelegate: UIResponder, UIApplicationDelegate {
                func application(_ application: UIApplication,
                                 configurationForConnecting session: UISceneSession,
                                 options: UIScene.ConnectionOptions) -> UISceneConfiguration {
                    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
                    configuration.delegateClass = SceneDelegate.self
                    return configuration
                }
            }

            class SceneDelegate: UIResponder, UIWindowSceneDelegate {
                var window: UIWindow?

                func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                           options: UIScene.ConnectionOptions) {
                    guard let scene = scene as? UIWindowScene else { return }
                    window = UIWindow(windowScene: scene)
                    window?.rootViewController = ViewController()
                    window?.makeKeyAndVisible()
                }
            }

            """
            files["\(name)/ViewController.swift"] = """
            import UIKit

            class ViewController: UIViewController {
                override func viewDidLoad() {
                    super.viewDidLoad()
                    view.backgroundColor = .systemBackground
                    let label = UILabel()
                    label.text = "Hello from \(module)"
                    label.translatesAutoresizingMaskIntoConstraints = false
                    view.addSubview(label)
                    NSLayoutConstraint.activate([
                        label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                        label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    ])
                }
            }

            """
        }
        do {
            for (path, text) in files {
                let file = folder.appendingPathComponent(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
        return folder
    }

    private static let catalogInfo = """
    {
      "info" : { "author" : "xcode", "version" : 1 }
    }
    """

    /// Uses a folder that Xcode 16 and later keep in step with the disk, so new files need no project changes.
    private static func projectFile(_ name: String, _ bundleIdentifier: String) -> String {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let ids = (1...12).map { String(format: "5850484F4E45%012X", $0) }
        func configuration(_ id: String, _ kind: String, _ settings: String) -> String {
            "\t\t\(id) = { isa = XCBuildConfiguration; buildSettings = {\n\(settings)\t\t}; name = \(kind); };\n"
        }
        let shared = """
        \t\t\tIPHONEOS_DEPLOYMENT_TARGET = \(Project.defaultDeploymentTarget);
        \t\t\tSDKROOT = iphoneos;
        \t\t\tSWIFT_VERSION = 5.0;

        """
        let target = """
        \t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
        \t\t\tCODE_SIGN_STYLE = Automatic;
        \t\t\tCURRENT_PROJECT_VERSION = 1;
        \t\t\tGENERATE_INFOPLIST_FILE = YES;
        \t\t\tINFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
        \t\t\tINFOPLIST_KEY_UILaunchScreen_Generation = YES;
        \t\t\tMARKETING_VERSION = 1.0;
        \t\t\tPRODUCT_BUNDLE_IDENTIFIER = \(quoted(bundleIdentifier));
        \t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
        \t\t\tTARGETED_DEVICE_FAMILY = "1,2";

        """
        let debug = "\t\t\tONLY_ACTIVE_ARCH = YES;\n\t\t\tSWIFT_OPTIMIZATION_LEVEL = \"-Onone\";\n"
        return """
        // !$*UTF8*$!
        {
        \tarchiveVersion = 1;
        \tclasses = {
        \t};
        \tobjectVersion = 77;
        \tobjects = {
        \t\t\(ids[0]) = { isa = PBXProject; attributes = { LastUpgradeCheck = 2650; }; buildConfigurationList = \(ids[7]); compatibilityVersion = "Xcode 16.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = \(ids[1]); productRefGroup = \(ids[2]); projectDirPath = ""; projectRoot = ""; targets = (\(ids[5])); };
        \t\t\(ids[1]) = { isa = PBXGroup; children = (\(ids[4]), \(ids[2])); sourceTree = "<group>"; };
        \t\t\(ids[2]) = { isa = PBXGroup; children = (\(ids[3])); name = Products; sourceTree = "<group>"; };
        \t\t\(ids[3]) = { isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = \(quoted(name + ".app")); sourceTree = BUILT_PRODUCTS_DIR; };
        \t\t\(ids[4]) = { isa = PBXFileSystemSynchronizedRootGroup; path = \(quoted(name)); sourceTree = "<group>"; };
        \t\t\(ids[5]) = { isa = PBXNativeTarget; buildConfigurationList = \(ids[6]); buildPhases = (5850484F4E4500000000000D, 5850484F4E4500000000000E, 5850484F4E4500000000000F); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (\(ids[4])); name = \(quoted(name)); productName = \(quoted(name)); productReference = \(ids[3]); productType = "com.apple.product-type.application"; };
        \t\t5850484F4E4500000000000D = { isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
        \t\t5850484F4E4500000000000E = { isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
        \t\t5850484F4E4500000000000F = { isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
        \t\t\(ids[6]) = { isa = XCConfigurationList; buildConfigurations = (\(ids[8]), \(ids[9])); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
        \t\t\(ids[7]) = { isa = XCConfigurationList; buildConfigurations = (\(ids[10]), \(ids[11])); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
        \(configuration(ids[8], "Debug", target))\(configuration(ids[9], "Release", target))\(configuration(ids[10], "Debug", shared + debug))\(configuration(ids[11], "Release", shared))\t};
        \trootObject = \(ids[0]);
        }

        """
    }
}
