import Foundation

/// The video files behind a Kodik episode, so it plays in the app's own
/// player with its own buttons instead of Kodik's web page.
/// Kodik's page asks its server for the links the same way: the page gives
/// signed parameters, its script names the address to ask, and the answer
/// holds one HLS stream per quality, its address lightly scrambled.
actor KodikStream {
    static let shared = KodikStream()

    private var cache: [URL: (links: [Int: URL], at: Date)] = [:]
    /// The address the player's script posts to, per script.
    private var endpoints: [String: String] = [:]

    /// Quality (360, 480, 720…) → HLS address; nil when Kodik didn't give them.
    /// `fresh`: the kept ones stopped working.
    func links(_ embed: URL, fresh: Bool = false) async -> [Int: URL]? {
        if !fresh, let hit = cache[embed], Date().timeIntervalSince(hit.at) < 30 * 60 { return hit.links }
        guard let host = embed.host, let page = await text(embed, referer: Prefs.site + "/") else {
            log("Kodik: страница плеера не открылась")
            return nil
        }
        guard let params = Self.match(#"urlParams\s*=\s*'([^']*)'"#, page),
              let json = try? JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any],
              let type = Self.match(#"vInfo\.type\s*=\s*'([^']*)'"#, page),
              let hash = Self.match(#"vInfo\.hash\s*=\s*'([^']*)'"#, page),
              let id = Self.match(#"vInfo\.id\s*=\s*'([^']*)'"#, page) else {
            log("Kodik: на странице плеера не нашлось данных серии")
            return nil
        }
        let base = "https://\(host)"
        let path = await endpoint(page: page, base: base)
        var form: [(String, String)] = []
        for key in ["d", "d_sign", "pd", "pd_sign", "ref", "ref_sign"] {
            guard let v = json[key] as? String else { continue }
            form.append((key, key == "ref" ? (v.removingPercentEncoding ?? v) : v))
        }
        form += [("bad_user", "false"), ("cdn_is_working", "true"),
                 ("type", type), ("hash", hash), ("id", id), ("info", "{}")]
        guard let url = URL(string: base + path) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(embed.absoluteString, forHTTPHeaderField: "Referer")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(form.map { "\(Self.enc($0.0))=\(Self.enc($0.1))" }.joined(separator: "&").utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = answer["links"] as? [String: Any] else {
            log("Kodik: сервер не дал ссылки на видео")
            return nil
        }
        var links: [Int: URL] = [:]
        for (key, value) in list {
            guard let q = Int(key), let first = (value as? [[String: Any]])?.first,
                  let src = first["src"] as? String, let address = Self.decode(src),
                  let u = URL(string: address.hasPrefix("//") ? "https:" + address : address) else { continue }
            links[q] = u
            KodikLines.know(u)
        }
        guard !links.isEmpty else {
            log("Kodik: ссылки на видео не прочитались")
            return nil
        }
        cache[embed] = (links, Date())
        return links
    }

    /// The whole file behind a stream: its address is the stream's without
    /// the «:hls:» tail. nil when the address looks different.
    static func file(_ stream: URL) -> URL? {
        let s = stream.absoluteString
        if let r = s.range(of: ".mp4:hls:") { return URL(string: String(s[..<r.lowerBound]) + ".mp4") }
        return stream.pathExtension == "mp4" ? stream : nil
    }

    /// The script says where to post, base64-encoded; "/ftor" when it can't be read.
    private func endpoint(page: String, base: String) async -> String {
        guard let script = Self.match(#"src="(/assets/js/app\.player[^"]*\.js)""#, page) else { return "/ftor" }
        if let known = endpoints[script] { return known }
        var path = "/ftor"
        if let url = URL(string: base + script), let js = await text(url, referer: base + "/"),
           let b64 = Self.match(#"type:"POST",url:atob\("([^"]+)"\)"#, js),
           let d = Data(base64Encoded: b64), let s = String(data: d, encoding: .utf8), s.hasPrefix("/") {
            path = s
        }
        endpoints[script] = path
        return path
    }

    private func text(_ url: URL, referer: String) async -> String? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Letters are shifted round the alphabet, then it's base64. The shift
    /// has been 18; others are tried in case Kodik changes it.
    static func decode(_ src: String) -> String? {
        if src.contains("//") { return src }
        for shift in [18] + (0..<26).filter({ $0 != 18 }) {
            let shifted = String(String.UnicodeScalarView(src.unicodeScalars.map { c -> Unicode.Scalar in
                let v = c.value
                if (65...90).contains(v) { return Unicode.Scalar((v - 65 + UInt32(shift)) % 26 + 65)! }
                if (97...122).contains(v) { return Unicode.Scalar((v - 97 + UInt32(shift)) % 26 + 97)! }
                return c
            }))
            let padded = shifted + String(repeating: "=", count: (4 - shifted.count % 4) % 4)
            if let d = Data(base64Encoded: padded), let s = String(data: d, encoding: .utf8),
               s.contains("//"), s.contains(".m3u8") || s.contains(".mp4") {
                return s
            }
        }
        return nil
    }

    private static func match(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func enc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
