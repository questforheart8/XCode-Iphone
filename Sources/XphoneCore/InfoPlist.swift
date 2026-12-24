import Foundation

enum InfoPlist {
    static func data(for project: Project, sdkVersion: String) throws -> Data {
        var plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": project.name,
            "CFBundleName": project.name,
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSRequiresIPhoneOS": true,
            "UIDeviceFamily": [1, 2],
            "UILaunchScreen": [String: Any](),
            "UISupportedInterfaceOrientations": [
                "UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
                "UIInterfaceOrientationLandscapeRight",
            ],
        ]
        if let url = project.infoPlist,
           let own = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            as? [String: Any] {
            // Skip values such as $(PRODUCT_NAME), which only Xcode fills in.
            plist.merge(own.filter { !(($0.value as? String)?.contains("$(") ?? false) }) { $1 }
        }
        // These must match what was built, whatever the project's own Info.plist says.
        plist["CFBundleExecutable"] = project.moduleName
        plist["CFBundleIdentifier"] = project.bundleIdentifier
        plist["CFBundleInfoDictionaryVersion"] = "6.0"
        plist["CFBundlePackageType"] = "APPL"
        plist["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
        plist["MinimumOSVersion"] = project.deploymentTarget
        plist["DTPlatformName"] = "iphoneos"
        plist["DTSDKName"] = "iphoneos\(sdkVersion)"
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
