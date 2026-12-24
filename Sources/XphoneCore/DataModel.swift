import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(CoreData)
import CoreData
#endif

/// A Core Data model from Xcode's editor. Apple's `momc` can't run on iPhone, but Core Data itself can make the same file.
struct DataModel: Equatable, Sendable {
    struct Attribute: Equatable, Sendable {
        var name: String, type: String, isOptional: Bool, isTransient: Bool, usesScalar: Bool
        var defaultValue: String?, className: String?, transformer: String?, renamed: String?
        var allowsExternalStorage: Bool
    }
    struct Relationship: Equatable, Sendable {
        var name: String, target: String, inverse: String?, deletion: String, renamed: String?
        var isOptional: Bool, toMany: Bool, isOrdered: Bool, minimum: Int, maximum: Int
    }
    struct Entity: Equatable, Sendable {
        var name: String, className: String, codeGeneration: String?, parent: String?, renamed: String?
        var isAbstract: Bool
        var attributes: [Attribute] = [], relationships: [Relationship] = []
        /// Groups of attribute names that must be unique together.
        var constraints: [[String]] = []
    }
    struct Version: Equatable, Sendable { var name: String, entities: [Entity], unsupported: [String] }

    let name: String
    let versions: [Version]
    let current: String

    init(_ folder: URL) throws {
        name = folder.deletingPathExtension().lastPathComponent
        versions = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xcdatamodel" }.sorted { $0.path < $1.path }
            .map { try Self.read($0) }
        struct Current: Decodable { let _XCCurrentVersionName: String }
        let note = (try? Data(contentsOf: folder.appendingPathComponent(".xccurrentversion")))
            .flatMap { try? PropertyListDecoder().decode(Current.self, from: $0) }
        guard let current = note.map({ ($0._XCCurrentVersionName as NSString).deletingPathExtension }) ?? versions.last?.name,
              versions.contains(where: { $0.name == current }) else { throw CocoaError(.fileReadCorruptFile) }
        self.current = current
    }

    static func read(_ file: URL) throws -> Version {
        let reader = Reader(), parser = XMLParser(data: try Data(contentsOf: file.appendingPathComponent("contents")))
        parser.delegate = reader
        guard parser.parse() else { throw CocoaError(.fileReadCorruptFile) }
        return Version(name: file.deletingPathExtension().lastPathComponent, entities: reader.entities, unsupported: reader.unsupported)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var entities: [Entity] = [], unsupported: [String] = []
        private var constraint: [String]?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes values: [String: String] = [:]) {
            func yes(_ key: String) -> Bool { values[key] == "YES" }
            let name = values["name"] ?? "", last = entities.count - 1
            switch element {
            case "entity":
                entities.append(Entity(name: name, className: values["representedClassName"] ?? "NSManagedObject",
                                       codeGeneration: values["codeGenerationType"], parent: values["parentEntity"],
                                       renamed: values["elementID"], isAbstract: yes("isAbstract")))
            case "attribute" where last >= 0:
                entities[last].attributes.append(Attribute(
                    name: name, type: values["attributeType"] ?? "", isOptional: yes("optional"), isTransient: yes("transient"),
                    usesScalar: yes("usesScalarValueType"), defaultValue: values["defaultValueString"] ?? values["defaultDateTimeInterval"],
                    className: values["customClassName"], transformer: values["valueTransformerName"], renamed: values["elementID"],
                    allowsExternalStorage: yes("allowsExternalBinaryDataStorage")))
            case "relationship" where last >= 0:
                let toMany = yes("toMany")
                entities[last].relationships.append(Relationship(
                    name: name, target: values["destinationEntity"] ?? "", inverse: values["inverseName"],
                    deletion: values["deletionRule"] ?? "Nullify", renamed: values["elementID"], isOptional: yes("optional"),
                    toMany: toMany, isOrdered: yes("ordered"), minimum: values["minCount"].flatMap { Int($0) } ?? 0,
                    maximum: values["maxCount"].flatMap { Int($0) } ?? (toMany ? 0 : 1)))
            case "uniquenessConstraint": constraint = []
            case "constraint": constraint?.append(values["value"] ?? "")
            case "fetchRequest", "fetchedProperty", "fetchIndex", "configuration", "composite":
                unsupported.append("\(element) \(name)")
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "uniquenessConstraint", let done = constraint, !entities.isEmpty {
                entities[entities.count - 1].constraints.append(done)
                constraint = nil
            }
        }
    }

    // MARK: Swift code

    /// The classes Xcode makes for entities whose code generation is "Class Definition" or "Category/Extension".
    func swiftSource() -> String? {
        let entities = versions.first { $0.name == current }?.entities ?? []
        let made = entities.filter { ["class", "category"].contains($0.codeGeneration) }
        guard !made.isEmpty else { return nil }
        func className(_ entity: String) -> String { entities.first { $0.name == entity }.map { Self.plain($0.className) } ?? "NSManagedObject" }
        return "import Foundation\nimport CoreData\n" + made.map { entity -> String in
            let type = Self.plain(entity.className)
            var code = ""
            if entity.codeGeneration == "class" {
                code += "\n@objc(\(type))\npublic class \(type): \(entity.parent.map(className) ?? "NSManagedObject") {}\n"
            }
            code += "\nextension \(type) {\n    @nonobjc public class func fetchRequest() -> NSFetchRequest<\(type)> {\n"
                + "        NSFetchRequest<\(type)>(entityName: \"\(entity.name)\")\n    }\n"
            for attribute in entity.attributes { code += "    @NSManaged public var \(attribute.name): \(Self.swiftType(attribute))\n" }
            for item in entity.relationships {
                let target = className(item.target)
                let type = item.toMany ? (item.isOrdered ? "NSOrderedSet?" : "NSSet?") : "\(target)?"
                code += "    @NSManaged public var \(item.name): \(type)\n"
            }
            code += "}\n"
            for item in entity.relationships where item.toMany {
                let title = item.name.prefix(1).uppercased() + item.name.dropFirst(), target = className(item.target)
                let set = item.isOrdered ? "NSOrderedSet" : "NSSet"
                code += """

                extension \(type) {
                    @objc(add\(title)Object:) @NSManaged public func addTo\(title)(_ value: \(target))
                    @objc(remove\(title)Object:) @NSManaged public func removeFrom\(title)(_ value: \(target))
                    @objc(add\(title):) @NSManaged public func addTo\(title)(_ values: \(set))
                    @objc(remove\(title):) @NSManaged public func removeFrom\(title)(_ values: \(set))
                }

                """
            }
            return code + "\nextension \(type): Identifiable {}\n"
        }.joined()
    }

    /// Class names can be written as `.Item` or `Module.Item`.
    private static func plain(_ name: String) -> String { String(name.split(separator: ".").last ?? "NSManagedObject") }

    private static func swiftType(_ attribute: Attribute) -> String {
        let scalars = ["Integer 16": "Int16", "Integer 32": "Int32", "Integer 64": "Int64", "Double": "Double", "Float": "Float", "Boolean": "Bool"]
        if let scalar = scalars[attribute.type] { return attribute.usesScalar ? scalar : "NSNumber?" }
        switch attribute.type {
        case "String": return "String?"
        case "Date": return attribute.usesScalar ? "TimeInterval" : "Date?"
        case "Binary": return "Data?"
        case "UUID": return "UUID?"
        case "URI": return "URL?"
        case "Decimal": return "NSDecimalNumber?"
        default: return attribute.className.map { $0 + "?" } ?? "NSObject?"
        }
    }

    // MARK: Compiled model

    #if canImport(CoreData)
    /// Writes the `.momd` folder that Core Data opens by name.
    func write(to folder: URL, moduleName: String) throws {
        let target = folder.appendingPathComponent(name + ".momd")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var hashes: [String: [String: Data]] = [:]
        for version in versions {
            let model = try Self.model(version, moduleName: moduleName)
            hashes[version.name] = model.entityVersionHashesByName
            try NSKeyedArchiver.archivedData(withRootObject: model, requiringSecureCoding: false)
                .write(to: target.appendingPathComponent(version.name + ".mom"))
        }
        try PropertyListSerialization.data(fromPropertyList: [
            "NSManagedObjectModel_CurrentVersionName": current, "NSManagedObjectModel_VersionHashes": hashes,
        ], format: .binary, options: 0).write(to: target.appendingPathComponent("VersionInfo.plist"))
    }

    static func model(_ version: Version, moduleName: String) throws -> NSManagedObjectModel {
        var made: [String: NSEntityDescription] = [:], links: [String: [String: NSRelationshipDescription]] = [:]
        for entity in version.entities {
            let item = NSEntityDescription()
            item.name = entity.name
            // Classes that Xphone writes carry their plain Objective-C name. Others are found through the module.
            item.managedObjectClassName = entity.className.hasPrefix(".") && entity.codeGeneration == nil
                ? moduleName + entity.className : plain(entity.className)
            item.isAbstract = entity.isAbstract
            if let old = entity.renamed { item.renamingIdentifier = old }
            made[entity.name] = item
        }
        for entity in version.entities {
            var properties: [NSPropertyDescription] = try entity.attributes.map(attribute)
            for link in entity.relationships {
                guard let target = made[link.target] else { throw CocoaError(.fileReadCorruptFile) }
                let item = NSRelationshipDescription()
                item.name = link.name
                item.destinationEntity = target
                item.isOptional = link.isOptional
                item.minCount = link.minimum
                item.maxCount = link.maximum
                item.isOrdered = link.isOrdered
                item.deleteRule = ["Cascade": .cascadeDeleteRule, "Deny": .denyDeleteRule, "No Action": .noActionDeleteRule][link.deletion] ?? .nullifyDeleteRule
                if let old = link.renamed { item.renamingIdentifier = old }
                links[entity.name, default: [:]][link.name] = item
                properties.append(item)
            }
            made[entity.name]!.properties = properties
        }
        for entity in version.entities {
            for link in entity.relationships {
                if let inverse = link.inverse { links[entity.name]![link.name]!.inverseRelationship = links[link.target]?[inverse] }
            }
            if !entity.constraints.isEmpty { made[entity.name]!.uniquenessConstraints = entity.constraints }
        }
        for parent in Set(version.entities.compactMap(\.parent)) {
            made[parent]?.subentities = version.entities.filter { $0.parent == parent }.compactMap { made[$0.name] }
        }
        let model = NSManagedObjectModel()
        model.entities = version.entities.compactMap { made[$0.name] }
        return model
    }

    private static func attribute(_ source: Attribute) throws -> NSAttributeDescription {
        let types: [String: NSAttributeType] = [
            "Integer 16": .integer16AttributeType, "Integer 32": .integer32AttributeType, "Integer 64": .integer64AttributeType,
            "Decimal": .decimalAttributeType, "Double": .doubleAttributeType, "Float": .floatAttributeType, "String": .stringAttributeType,
            "Boolean": .booleanAttributeType, "Date": .dateAttributeType, "Binary": .binaryDataAttributeType, "UUID": .UUIDAttributeType,
            "URI": .URIAttributeType, "Transformable": .transformableAttributeType,
        ]
        guard let type = types[source.type] else { throw CocoaError(.featureUnsupported) }
        let item = NSAttributeDescription()
        item.name = source.name
        item.attributeType = type
        item.isOptional = source.isOptional
        item.isTransient = source.isTransient
        item.allowsExternalBinaryDataStorage = source.allowsExternalStorage
        if let old = source.renamed { item.renamingIdentifier = old }
        if type == .transformableAttributeType {
            item.valueTransformerName = source.transformer ?? "NSSecureUnarchiveFromData"
            if let name = source.className { item.attributeValueClassName = name }
        }
        if let text = source.defaultValue {
            switch type {
            case .stringAttributeType: item.defaultValue = text
            case .booleanAttributeType: item.defaultValue = text == "YES"
            case .dateAttributeType: item.defaultValue = Double(text).map { Date(timeIntervalSinceReferenceDate: $0) }
            case .decimalAttributeType: item.defaultValue = NSDecimalNumber(string: text)
            case .UUIDAttributeType: item.defaultValue = UUID(uuidString: text)
            case .URIAttributeType: item.defaultValue = URL(string: text)
            case .doubleAttributeType, .floatAttributeType: item.defaultValue = Double(text)
            case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType: item.defaultValue = Int(text)
            default: break
            }
        }
        return item
    }
    #endif
}
