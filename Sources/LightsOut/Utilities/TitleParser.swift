import Foundation

struct ParsedMediaFilename: Sendable, Equatable {
    var cleanTitle: String
    var year: Int?
    var season: Int?
    var episode: Int?
    var qualityTags: [String]
}

enum TitleParser {
    static func parse(_ raw: String) -> ParsedMediaFilename {
        var working = stripInvisibleChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common video extensions (case-insensitive)
        let extRegex = #/\.(mkv|mp4|mov|avi|ts|m2ts|flv|wmv|webm|m4v|rmvb|mpg|mpeg|iso)$/#.ignoresCase()
        working = working.replacing(extRegex, with: "")

        // Extract quality/encoding tags before cleaning (use token boundaries
        // on short English codes so words like Adventure / Highlander / 杜比全景声
        // don't false-match as DV / 高码 / 全集).
        // NOTE: explicit separator classes instead of \b — Swift Regex
        // word boundaries do not fire reliably next to CJK text / dots
        // in these filenames (".HDR10." / ".1080p." were missed).
        func hasToken(_ pattern: Regex<Substring>) -> Bool {
            working.firstMatch(of: pattern) != nil
        }
        var tags: [String] = []
        if hasToken(#/(?:(?:^|[^A-Za-z0-9])(?:2160p|4k|uhd|3840x2160)(?:$|[^A-Za-z0-9])|4K)/#.ignoresCase()) { tags.append("4K") }
        if hasToken(#/(?:(?:^|[^A-Za-z0-9])(?:remux|blu-?ray|bdrip)(?:$|[^A-Za-z0-9])|原盘|原画)/#.ignoresCase()) { tags.append("原画") }
        if hasToken(#/(?:(?:^|[^A-Za-z0-9])(?:dolby|dovi|dv|atmos)(?:$|[^A-Za-z0-9])|杜比)/#.ignoresCase()) { tags.append("杜比") }
        if hasToken(#/(?:^|[^A-Za-z0-9])(?:hdr10\+?|hdr|hlg)(?:$|[^A-Za-z0-9])/#.ignoresCase()) { tags.append("HDR") }
        if hasToken(#/(?:(?:^|[^A-Za-z0-9])(?:hq|60fps|120fps)(?:$|[^A-Za-z0-9])|高码|高帧)/#.ignoresCase()) { tags.append("高码") }
        if hasToken(#/(?:^|[^A-Za-z0-9])(?:1080[pi]|fhd)(?:$|[^A-Za-z0-9])/#.ignoresCase()) { tags.append("1080P") }
        if hasToken(#/(?:全集|完结|全\s*\d+\s*[集话期]|(?:^|[^A-Za-z0-9])complete(?:$|[^A-Za-z0-9]))/#.ignoresCase()) { tags.append("全集") }

        // Extract year (1900-2035)
        var year: Int?
        if let match = working.firstMatch(of: #/(?:^|[\s._\-\(\[（【])(19\d{2}|20[0-3]\d)(?:$|[\s._\-\)\]）】])/#) {
            year = Int(match.1)
        }

        // Extract season/episode like S01E03 or E03 or 第03集
        var season: Int?
        var episode: Int?
        if let se = working.firstMatch(of: #/[Ss](\d{1,2})[Ee](\d{1,3})/#) {
            season = Int(se.1)
            episode = Int(se.2)
        } else if let zh = working.firstMatch(of: #/第\s*(\d{1,3})\s*[集话期]/#) {
            episode = Int(zh.1)
        } else if let ep = working.firstMatch(of: #/(?:^|[\s._\-\[])[Ee][Pp]?(\d{1,3})(?:$|[\s._\-\]])/#) {
            episode = Int(ep.1)
        }

        // Cut at the first release/quality/audio/subtitle marker so trailing
        // noise ("蓝光原盘 杜比全景声 国英双音轨 112.9G", "DTS5.1+HIFI...")
        // never pollutes the title or poster lookup query.
        var clean = extractLeadingTitle(working)
        if clean.isEmpty {
            clean = working
                .replacing(#/【[^】]*】|\[[^\]]*\]/#, with: " ")
                .replacing(#/[._]+/#, with: " ")
                .replacing(#/\s{2,}/#, with: " ")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·&+/")))
        }
        if clean.isEmpty {
            clean = working
        }

        return ParsedMediaFilename(
            cleanTitle: clean,
            year: year,
            season: season,
            episode: episode,
            qualityTags: Array(tags.prefix(4))
        )
    }

    /// Removes zero-width and bidi control marks (e.g. U+200E LRM) that
    /// frequently sneak into scraped PanSou titles.
    static func stripInvisibleChars(_ text: String) -> String {
        text.unicodeScalars.filter { scalar in
            let v = scalar.value
            if (0x200B...0x200F).contains(v) { return false }
            if (0x202A...0x202E).contains(v) { return false }
            if (0x2060...0x206F).contains(v) { return false }
            if v == 0xFEFF { return false }
            return true
        }.map(String.init).joined()
    }

    /// Takes the leading title portion before the first release, quality,
    /// audio, subtitle, size, year, or episode token.
    static func extractLeadingTitle(_ raw: String) -> String {
        var s = stripInvisibleChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip file extension first
        s = s.replacing(#/\.(mkv|mp4|mov|avi|ts|m2ts|flv|wmv|webm|m4v|rmvb|mpg|mpeg|iso)$/#.ignoresCase(), with: "")
        // Drop leading bracket tags ONLY when they look like promo/tech tags
        // (e.g. 【4K】, [1080p], [HDR]), keeping real names like [埃什夫·泰克].
        while let m = s.firstMatch(of: #/^(?:【([^】]+)】|\[([^\]]+)\])\s*/#) {
            let inner = String(m.1 ?? m.2 ?? "")
            if isLikelyTagToken(inner) {
                s = String(s[m.range.upperBound...])
            } else {
                break
            }
        }
        // Unwrap a leading bracketed real title: "[埃什夫·泰克]（2026）..." -> "埃什夫·泰克"
        if let m = s.firstMatch(of: #/^(?:【([^】]+)】|\[([^\]]+)\])/#) {
            let inner = String(m.1 ?? m.2 ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty && !isLikelyTagToken(inner) {
                return sanitizeTitleCandidate(inner)
            }
        }
        // Normalize separators before scanning markers
        s = s.replacing(#/[._]+/#, with: " ")
        // Stop at the first noisy release marker (Chinese or English/tech)
        let stopPattern = #/(?:^|[\s\-\(\[（【&+/])(?:蓝光原盘|蓝光|原盘|原画|杜比视界|杜比全景声|杜比|高码率|高码|高帧率|高帧|国英双音轨|国英双语音轨|国英双|国粤双|双音轨|双语音轨|音轨|特效字幕|中英字幕|简繁|双语|中字|内封|内嵌|外挂|国语|粤语|未删减|加长版|导演剪辑版|修复版|抢先版|典藏版|珍藏版|全集|完结|共\s*\d+\s*[集话期GB]?|\d+(?:\.\d+)?\s*[GT]B?\b|(?:2160|1080|720|480)[pi]\b|4K\b|UHD\b|FHD\b|SDR\b|HDR10\+?\b|HDR\b|HLG\b|DoVi\b|DV\b|REMUX\b|Blu-?Ray\b|BDRip\b|BRRip\b|DVDRip\b|HDTV\b|WEB-?DL\b|WEBRip\b|x26[45]\b|HEVC\b|H\s*26[45]\b|DTS\b|DDP\b|DD\s*5\b|AAC\b|AC3\b|FLAC\b|FALC\b|LPCM\b|Atmos\b|TrueHD\b|HIFI\b|\d+Audios\b|HQ\b|60fps\b|120fps\b|AMZN\b|DSNP\b|ATVP\b|NF\b|iTunes\b|[Ss]\d{1,2}[Ee]\d{1,3}\b|第\s*\d{1,3}\s*[集话期]|(?:19\d{2}|20[0-3]\d)(?:$|[\s\-\)\]）】]))/#.ignoresCase()
        if let m = s.firstMatch(of: stopPattern) {
            if m.range.lowerBound == s.startIndex {
                return ""
            }
            s = String(s[..<m.range.lowerBound])
        }
        return sanitizeTitleCandidate(s)
    }

    /// Ordered, deduplicated lookup candidates for poster/metadata scraping.
    /// Prioritizes the clean leading title, handles bracketed real names in
    /// subtitles (when the main title is just genre tags like "土耳其剧/悬疑"),
    /// and falls back to the episode filename (e.g. "Resident.Evil.2026...").
    static func posterSearchCandidates(
        title: String,
        subtitle: String? = nil,
        episodeTitle: String? = nil,
        year: Int? = nil
    ) -> [(query: String, year: Int?)] {
        var result: [(query: String, year: Int?)] = []
        var seen = Set<String>()

        func add(_ raw: String?, candidateYear: Int?) {
            guard let raw else { return }
            let cleaned = sanitizeTitleCandidate(raw)
            guard isUsableQuery(cleaned) else { return }
            let key = cleaned.lowercased()
            guard seen.insert(key).inserted else { return }
            result.append((cleaned, candidateYear))
        }

        let titleYear = year ?? parseYear(from: title)
        let subYear = year ?? subtitle.flatMap(parseYear(from:))
        let epYear = year ?? episodeTitle.flatMap(parseYear(from:))

        let titleIsGenreLike = looksLikeGenreTags(title)
        let subtitleBracketTitle = subtitle.flatMap(extractBracketedRealTitle)

        // If the main title is obviously genre tags (e.g. "土耳其剧/悬疑/动作/犯罪]"),
        // put the subtitle's real bracketed title first.
        if titleIsGenreLike, let bracket = subtitleBracketTitle {
            add(bracket, candidateYear: subYear ?? titleYear)
        }

        let mainLead = extractLeadingTitle(title)
        add(mainLead, candidateYear: titleYear)

        if let bracket = subtitleBracketTitle {
            add(bracket, candidateYear: subYear ?? titleYear)
        }

        if let subtitle, subtitle != title {
            let subLead = extractLeadingTitle(subtitle)
            add(subLead, candidateYear: subYear ?? titleYear)
        }

        if let episodeTitle {
            let epLead = extractLeadingTitle(episodeTitle)
            add(epLead, candidateYear: epYear ?? titleYear)
        }

        // Last-resort short name before a colon ("生化危机：爆发夜" -> "生化危机")
        if let colonMatch = mainLead.firstMatch(of: #/[：:]/#) {
            let prefix = String(mainLead[..<colonMatch.range.lowerBound])
            add(prefix, candidateYear: titleYear)
        }

        return result
    }

    private static func parseYear(from text: String) -> Int? {
        let s = stripInvisibleChars(text)
        guard let m = s.firstMatch(of: #/(?:^|[\s._\-\(\[（【])(19\d{2}|20[0-3]\d)(?:$|[\s._\-\)\]）】])/#) else {
            return nil
        }
        return Int(m.1)
    }

    private static func extractBracketedRealTitle(_ raw: String) -> String? {
        let s = stripInvisibleChars(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = s.firstMatch(of: #/^(?:【([^】]+)】|\[([^\]]+)\])/#) else { return nil }
        let inner = sanitizeTitleCandidate(String(m.1 ?? m.2 ?? ""))
        guard !inner.isEmpty, !isLikelyTagToken(inner), !looksLikeGenreTags(inner) else { return nil }
        return inner
    }

    private static func isLikelyTagToken(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        return t.wholeMatch(of: #/(?:4K|2160p|1080[pi]|720p|HDR10\+?|HDR|SDR|DV|REMUX|HEVC|HQ|BD|国语|粤语|双语|中字|全集|完结|更至[^\]】\s]+|合集|更新[^\]】\s]+|无水印|未删减|19\d{2}|20[0-3]\d|\s|[-._+])*/#.ignoresCase()) != nil
    }

    private static func looksLikeGenreTags(_ raw: String) -> Bool {
        let s = stripInvisibleChars(raw)
        let slashes = s.filter { $0 == "/" }.count
        return slashes >= 2
    }

    private static func isUsableQuery(_ s: String) -> Bool {
        guard s.count >= 2 else { return false }
        guard !looksLikeGenreTags(s) else { return false }
        // Reject purely numeric filenames like "01"
        return s.rangeOfCharacter(from: .letters) != nil
    }

    private static func sanitizeTitleCandidate(_ text: String) -> String {
        stripInvisibleChars(text)
            .replacing(#/\s{2,}/#, with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·&+/：:([{（【] 】）})")))
    }

    static func extractQuarkShare(from text: String) -> (pwdID: String, passcode: String?, normalizedURL: String)? {
        let pattern = #"https?://pan\.quark\.cn/s/([A-Za-z0-9]+)(?:\?[^ \s\u4e00-\u9fa5]*)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              let idRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let pwdID = String(text[idRange])
        var passcode: String?
        if let pwdMatch = text.firstMatch(of: #/(?:提取码|密码|(?:^|[^A-Za-z0-9])(?:pwd|code))\s*[:：=]?\s*([A-Za-z0-9]{4,8})(?:$|[^A-Za-z0-9])/#.ignoresCase()) {
            passcode = String(pwdMatch.1)
        }
        return (pwdID, passcode, "https://pan.quark.cn/s/\(pwdID)")
    }

    static func detectProvider(from urlString: String) -> CloudDriveProvider {
        // Host-based, never substring: "file:///x/pan.quark.cn/..." or a
        // path/query mentioning a provider must not classify as that
        // provider.
        let host = URL(string: urlString)?.host?.lowercased()
            ?? URL(string: "https://" + urlString)?.host?.lowercased()
        guard let host else { return .other }
        func hostIs(_ domain: String) -> Bool {
            host == domain || host.hasSuffix("." + domain)
        }
        if hostIs("pan.quark.cn") { return .quark }
        if hostIs("alipan.com") || hostIs("aliyundrive.com") { return .aliyun }
        if hostIs("drive.uc.cn") { return .uc }
        if hostIs("pan.baidu.com") { return .baidu }
        if hostIs("115.com") || hostIs("115cdn.com") || hostIs("anxia.com") { return .drive115 }
        if hostIs("123pan.com") || hostIs("123684.com") || hostIs("123865.com") || hostIs("123912.com") { return .drive123 }
        return .other
    }
}
