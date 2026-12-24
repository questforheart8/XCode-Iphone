import Foundation

enum InfoPlist {
    /// Icon files in the app, with their size in pixels.
    static let iconFiles = [("AppIcon60x60@2x.png", 120), ("AppIcon60x60@3x.png", 180),
                            ("AppIcon76x76@2x~ipad.png", 152), ("AppIcon83.5x83.5@2x~ipad.png", 167)]

    static func data(for project: Project, sdkVersion: String) throws -> Data {
        var plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleName": project.name,
            "UIDeviceFamily": [1, 2],
        ]
        if project.kind == .app {
            plist["LSRequiresIPhoneOS"] = true
            plist["UILaunchScreen"] = [String: Any]()
            plist["UISupportedInterfaceOrientations"] = [
                "UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight",
            ]
        }
        for (key, value) in project.infoValues { plist[key] = typed(value, for: key) }
        plist.merge(try own(project)) { $1 }
        // These must match what was built. The project already took its own Info.plist's name and version.
        plist["CFBundleDisplayName"] = project.displayName
        plist["CFBundleShortVersionString"] = project.version
        plist["CFBundleVersion"] = project.buildNumber
        plist["CFBundleExecutable"] = project.moduleName
        plist["CFBundleIdentifier"] = project.bundleIdentifier
        plist["CFBundleInfoDictionaryVersion"] = "6.0"
        plist["CFBundlePackageType"] = project.kind == .app ? "APPL" : "XPC!"
        plist["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
        plist["MinimumOSVersion"] = project.deploymentTarget
        plist["DTPlatformName"] = "iphoneos"
        plist["DTSDKName"] = "iphoneos\(sdkVersion)"
        if project.keepsLog {
            // Shows the app's documents, where the log is, in the Files app.
            plist["UIFileSharingEnabled"] = true
            plist["LSSupportsOpeningDocumentsInPlace"] = true
        }
        // Storyboards aren't built, and an app that names a missing one crashes when it opens.
        plist = withoutStoryboards(plist)
        if project.kind == .app, project.icon != nil {
            plist["CFBundleIcons"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"]]]
            plist["CFBundleIcons~ipad"] = [
                "CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"]],
            ]
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// The project's own Info.plist, with its variables filled in.
    static func own(_ project: Project) throws -> [String: Any] {
        guard let data = try project.infoProperties ?? project.infoPlist.map({ try Data(contentsOf: $0) }) else { return [:] }
        guard let own = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return own.compactMapValues { fill($0, project) }
    }

    /// Build settings are all text, but some Info.plist keys need a list or a yes/no value.
    private static func typed(_ value: String, for key: String) -> Any {
        if value == "YES" || value == "NO" { return value == "YES" }
        if key.hasPrefix("UISupportedInterfaceOrientations") { return value.split(separator: " ").map(String.init) }
        return value
    }

    /// Fills in the variables Xcode would, such as `$(PRODUCT_NAME)`. Values with unknown ones are dropped.
    private static func fill(_ value: Any, _ project: Project) -> Any? {
        if let list = value as? [Any] { return list.compactMap { fill($0, project) } }
        if let group = value as? [String: Any] { return group.compactMapValues { fill($0, project) } }
        guard var text = value as? String else { return value }
        for (name, replacement) in [
            "PRODUCT_NAME": project.name, "PRODUCT_MODULE_NAME": project.moduleName, "TARGET_NAME": project.name,
            "EXECUTABLE_NAME": project.moduleName, "PRODUCT_BUNDLE_IDENTIFIER": project.bundleIdentifier,
            "MARKETING_VERSION": project.version, "CURRENT_PROJECT_VERSION": project.buildNumber,
            "DEVELOPMENT_LANGUAGE": "en",
        ] { text = text.replacingOccurrences(of: "$(\(name))", with: replacement) }
        return text.contains("$(") ? nil : text
    }

    private static func withoutStoryboards(_ group: [String: Any]) -> [String: Any] {
        let keys: Set<String> = ["UIMainStoryboardFile", "UILaunchStoryboardName", "UISceneStoryboardFile", "NSMainNibFile"]
        return group.filter { !keys.contains($0.key) && !$0.key.hasPrefix("UIMainStoryboardFile~") }.mapValues { value in
            if let inner = value as? [String: Any] { return withoutStoryboards(inner) }
            if let list = value as? [[String: Any]] { return list.map(withoutStoryboards) }
            return value
        }
    }
}
