import Foundation
import OrefModels

typealias NightTimeConfiguration = OrefModels.NightTimeConfiguration

final class NightTimeConfigurationTransformer: ValueTransformer {
    override class func transformedValueClass() -> AnyClass {
        NSData.self
    }

    override class func allowsReverseTransformation() -> Bool {
        true
    }

    override func transformedValue(_ value: Any?) -> Any? {
        guard let box = value as? NightTimeConfigurationBox else {
            print("\(#function) cast issue")
            return nil
        }

        do {
            return try NSKeyedArchiver.archivedData(withRootObject: box, requiringSecureCoding: true)
        } catch {
            print("NightTimeConfigurationTransformer encode error:", error)
            return nil
        }
    }

    override func reverseTransformedValue(_ value: Any?) -> Any? {
        guard let data = value as? Data else {
            print("\(#function) nil data value")
            return nil
        }

        do {
            return try NSKeyedUnarchiver.unarchivedObject(
                ofClass: NightTimeConfigurationBox.self,
                from: data
            )
        } catch {
            print("NightTimeConfigurationTransformer decode error:", error)
            return nil
        }
    }
}
