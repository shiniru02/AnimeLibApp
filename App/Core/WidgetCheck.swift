import Foundation

/// Whether iOS can run the widget that draws the Dynamic Island. Tools that
/// sign the app again may leave the widget out, or sign it with a profile made
/// for the app alone: then an activity starts well and stays empty.
enum WidgetCheck {
    /// What is wrong with the widget; nil: nothing is known to be.
    static let problem: String? = {
        let app = Bundle.main
        let widget = app.builtInPlugInsURL
            .flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?
            .first { $0.pathExtension == "appex" }.flatMap(Bundle.init(url:))
        return problem(app: app.bundleIdentifier ?? "", appProfile: signedFor(app),
                       widget: widget?.bundleIdentifier, widgetProfile: widget.flatMap(signedFor))
    }()

    /// `…Profile`: the id a profile was made for; nil without one, as on a simulator.
    static func problem(app: String, appProfile: String?, widget: String?, widgetProfile: String?) -> String? {
        guard let widget else { return "виджета в приложении нет" }
        guard widget.hasPrefix(app + ".") else { return "виджет \(widget) не относится к приложению \(app)" }
        guard appProfile != nil || widgetProfile != nil else { return nil }
        guard let widgetProfile else { return "у виджета нет своей подписи" }
        return covers(widgetProfile, widget) ? nil : "виджет \(widget) подписан для \(widgetProfile)"
    }

    /// «TEAM.a.b», «TEAM.a.*» or «TEAM.*» against an app's id.
    static func covers(_ profile: String, _ id: String) -> Bool {
        let name = profile.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""
        return name.hasSuffix("*") ? id.hasPrefix(name.dropLast()) : name == id
    }

    private static func signedFor(_ bundle: Bundle) -> String? {
        SharedCovers.profile(of: bundle)?["application-identifier"] as? String
    }

    /// For the log.
    static var line: String {
        "Подпись: \(Bundle.main.bundleIdentifier ?? "?") по профилю \(signedFor(.main) ?? "нет"), остров: \(problem ?? "виджет на месте")"
    }
}
