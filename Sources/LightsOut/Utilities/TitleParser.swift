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
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common video extensions
        let extRegex = #/\.(mkv|mp4|mov|avi|ts|m2ts|flv|wmv|webm|m4v|rmvb|iso)$/#
        working = working.replacing(extRegex, with: "")

        // Extract quality/encoding tags before cleaning
        let lower = working.lowercased()
        var tags: [String] = []
        let tagMatchers: [(String, [String])] = [
            ("4K", ["2160p", "4k", "uhd", "3840x2160"]),
            ("原画", ["remux", "bluray", "blu-ray", "bdrip", "原盘", "原画"]),
            ("杜比", ["dolby", "dovi", "dv", "atmos", "杜比"]),
            ("HDR", ["hdr10+", "hdr10", "hdr", "hlg"]),
            ("高码", ["hq", "high", "高码", "高帧", "60fps", "120fps"]),
            ("1080P", ["1080p", "1080i", "fhd"]),
            ("全集", ["全集", "完结", "complete", "全"])
        ]
        for (label, needles) in tagMatchers {
            if needles.contains(where: { lower.contains($0) }) {
                tags.append(label)
            }
        }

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

        // Strip bracketed promo prefixes/suffixes and technical suffixes
        var clean = working
        clean = clean.replacing(#/【[^】]*】|\[[^\]]*\]/#, with: " ")
        clean = clean.replacing(#/\b(2160p|1080p|1080i|720p|4K|UHD|FHD|HD|HDR10\+?|HDR|HLG|DoVi|DV|BluRay|Blu-Ray|REMUX|WEB-?DL|WEBRip|x264|x265|HEVC|H\.?264|H\.?265|AAC|AC3|DTS|DDP5\.1|Atmos|TrueHD|60fps|120fps|HQ|FLAC)\b/#.ignoresCase(), with: " ")
        clean = clean.replacing(#/[Ss]\d{1,2}[Ee]\d{1,3}|第\s*\d{1,3}\s*[集话期]/#, with: " ")
        clean = clean.replacing(#/[._]+/#, with: " ")
        if let y = year {
            clean = clean.replacing("\(y)", with: " ")
        }
        clean = clean.replacing(#/\(\s*\)|（\s*）/#, with: " ")
        clean = clean.replacing(#/\s{2,}/#, with: " ").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·")))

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
        if let pwdMatch = text.firstMatch(of: #/(?:提取码|密码|pwd|code)\s*[:：=]?\s*([A-Za-z0-9]{4,8})/#.ignoresCase()) {
            passcode = String(pwdMatch.1)
        }
        return (pwdID, passcode, "https://pan.quark.cn/s/\(pwdID)")
    }

    static func detectProvider(from urlString: String) -> CloudDriveProvider {
        let lower = urlString.lowercased()
        if lower.contains("pan.quark.cn") { return .quark }
        if lower.contains("alipan.com") || lower.contains("aliyundrive.com") { return .aliyun }
        if lower.contains("drive.uc.cn") { return .uc }
        if lower.contains("pan.baidu.com") { return .baidu }
        if lower.contains("115.com") || lower.contains("115cdn.com") || lower.contains("anxia.com") { return .drive115 }
        if lower.contains("123pan.com") || lower.contains("123684.com") || lower.contains("123865.com") || lower.contains("123912.com") { return .drive123 }
        return .other
    }
}
