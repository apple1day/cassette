import Foundation

/// Classify device metadata conservatively; an arbitrary watch is not an Apple Watch.
enum HealthSourceIdentity {
    static func isAppleWatch(productType: String?, model: String?, manufacturer: String?) -> Bool {
        let product = normalized(productType)
        let model = normalized(model)
        let maker = normalized(manufacturer)
        if product.range(of: #"^watch[0-9]+,[0-9]+$"#, options: .regularExpression) != nil { return true }
        if model == "apple watch" || model.hasPrefix("apple watch ") { return true }
        let appleManufacturer = maker == "apple" || maker == "apple inc." || maker == "apple inc"
        return appleManufacturer && (model == "watch" || model.hasPrefix("watch "))
    }

    /// True only for samples produced by Apple itself (Apple Watch or the iPhone Health
    /// app). Third-party apps sharing records into Apple Health are excluded from summaries.
    static func isAppleOwnSource(bundleIdentifier: String, productType: String?, model: String?, manufacturer: String?) -> Bool {
        let maker = normalized(manufacturer)
        if maker == "apple" || maker == "apple inc." || maker == "apple inc" { return true }
        if bundleIdentifier.lowercased().hasPrefix("com.apple.health") { return true }
        return isAppleWatch(productType: productType, model: model, manufacturer: manufacturer)
    }

    private static func normalized(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
