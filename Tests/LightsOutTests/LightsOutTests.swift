import Foundation
import Testing
@testable import LightsOut

@Suite("TitleParser")
struct TitleParserTests {
    @Test func `parses 4K HDR filename cleanly`() {
        let parsed = TitleParser.parse("【4K】流浪地球2.2023.2160p.HDR10.DoVi.REMUX.mkv")
        #expect(parsed.year == 2023)
        #expect(parsed.qualityTags.contains("4K"))
        #expect(parsed.qualityTags.contains("HDR"))
        #expect(parsed.qualityTags.contains("杜比"))
        #expect(parsed.qualityTags.contains("原画"))
        #expect(parsed.cleanTitle.contains("流浪地球2"))
    }

    @Test func `strips chinese release tags for poster lookup`() {
        let parsed = TitleParser.parse("情圣 3 2025 SDR 杜比视界 高码率 DTS-HD MA")
        #expect(parsed.year == 2025)
        #expect(parsed.cleanTitle == "情圣 3")
        let parsed2 = TitleParser.parse("生化危机：爆发夜 蓝光原盘 杜比视界")
        #expect(parsed2.cleanTitle == "生化危机：爆发夜")
    }

    @Test func `extracts clean leading poster lookup candidates from noisy titles`() {
        let c1 = TitleParser.posterSearchCandidates(
            title: "生化危机：爆发夜 蓝光原盘 杜比全景声国英双音轨 112 9G",
            subtitle: "生化危机：爆发夜 4K蓝光原盘REMUX HDR10 杜比全景声国英双音轨 【内封简繁英双语字幕】 112.9G",
            episodeTitle: "Resident.Evil.2026.1080p.AMZN.WEB-DL.DDP5.1.H.265.mkv",
            year: nil
        )
        #expect(c1.first?.query == "生化危机：爆发夜")
        #expect(c1.contains { $0.query == "Resident Evil" && $0.year == 2026 })
        #expect(c1.contains { $0.query == "生化危机" })

        let c2 = TitleParser.posterSearchCandidates(
            title: "情圣3\u{200E} SDR 杜比视界 高码率 DTS5 1+FALC2 0+ +HIFI 8Audios 中字 肖央/谭卓/乔杉",
            subtitle: "情圣3\u{200E} (2025) 4K HDR SDR DV杜比视界 HQ高码率",
            episodeTitle: "4K DV杜比视界 高码率.mkv",
            year: 2025
        )
        #expect(c2.first?.query == "情圣3")
        #expect(c2.first?.year == 2025)
        #expect(c2.count == 1)

        let c3 = TitleParser.posterSearchCandidates(
            title: "土耳其剧/悬疑/动作/犯罪]",
            subtitle: "[埃什夫·泰克]（2026）土耳其剧/悬疑/动作/犯罪]",
            episodeTitle: "01.mp4",
            year: 2026
        )
        #expect(c3.first?.query == "埃什夫·泰克")
        #expect(c3.first?.year == 2026)
    }

    @Test func `parses season and episode numbers`() {
        let parsed = TitleParser.parse("三体.S01E08.1080p.WEB-DL.mp4")
        #expect(parsed.season == 1)
        #expect(parsed.episode == 8)
        #expect(parsed.qualityTags.contains("1080P"))
    }

    @Test func `respects word boundaries when tagging quality tokens`() {
        let dolbyAtmos = TitleParser.parse("沙丘 2021 杜比全景声 4K.MKV")
        #expect(dolbyAtmos.qualityTags.contains("杜比"))
        #expect(!dolbyAtmos.qualityTags.contains("全集"))

        let dvdAdventure = TitleParser.parse("Adventure.of.Highlander.1999.DVDRip.avi")
        #expect(!dvdAdventure.qualityTags.contains("杜比"))
        #expect(!dvdAdventure.qualityTags.contains("高码"))
        #expect(dvdAdventure.year == 1999)
    }

    @Test func `extracts quark share url and passcode`() {
        let input = "分享链接 https://pan.quark.cn/s/abc123DEF456 提取码: x9K2"
        let extracted = TitleParser.extractQuarkShare(from: input)
        #expect(extracted?.pwdID == "abc123DEF456")
        #expect(extracted?.passcode == "x9K2")
        #expect(extracted?.normalizedURL == "https://pan.quark.cn/s/abc123DEF456")
    }
}

@Suite("Subtitle and Danmaku Parsers")
struct MediaTextParsersTests {
    @Test func `parses SRT cues`() {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,500
        你好，世界

        2
        00:00:05,200 --> 00:00:08,000
        关灯开看
        """
        let cues = SubtitleParser.parse(data: Data(srt.utf8), fileExtension: "srt")
        #expect(cues.count == 2)
        #expect(cues[0].text == "你好，世界")
        #expect(cues[1].startSeconds == 5.2)
    }

    @Test func `parses ASS dialogue and strips override tags`() {
        let ass = """
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:02.00,0:00:05.00,Default,,0,0,0,,{\\an8}第一行\\N第二行
        """
        let cues = SubtitleParser.parse(data: Data(ass.utf8), fileExtension: "ass")
        #expect(cues.count == 1)
        #expect(cues[0].text == "第一行\n第二行")
    }

    @Test func `parses dandanplay xml danmaku`() {
        let xml = """
        <i>
        <d p="12.5,1,25,16777215,1700000000,0,abc,1">前方高能</d>
        <d p="20.0,5,25,16711680,1700000001,0,def,2">顶部测试</d>
        </i>
        """
        let comments = DanmakuXMLParser.parse(data: Data(xml.utf8))
        #expect(comments.count == 2)
        #expect(comments[0].text == "前方高能")
        #expect(comments[1].mode == .top)
        #expect(comments[1].colorHex == 0xFF0000)
    }

    @Test func `decodes GB18030 and BOM-less UTF-16 subtitles without mojibake`() {
        let srt = "1\r\n00:00:01,000 --> 00:00:03,000\r\n中文字幕测试\r\n"
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let gbData = srt.data(using: gbEncoding) {
            let gbCues = SubtitleParser.parse(data: gbData, fileExtension: "srt")
            #expect(gbCues.count == 1)
            #expect(gbCues[0].text == "中文字幕测试")
        }

        // BOM-less UTF-16LE (common on Windows subtitle tools)
        var utf16LEBytes: [UInt8] = []
        for unit in srt.utf16 {
            utf16LEBytes.append(UInt8(unit & 0xFF))
            utf16LEBytes.append(UInt8(unit >> 8))
        }
        let utf16Cues = SubtitleParser.parse(data: Data(utf16LEBytes), fileExtension: "srt")
        #expect(utf16Cues.count == 1)
        #expect(utf16Cues[0].text == "中文字幕测试")
    }

    @Test func `merges overlapping bilingual ASS cues and skips vector drawings`() {
        let ass = """
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,谎言的代价是什么
        Dialogue: 0,0:00:01.20,0:00:05.20,English,,0,0,0,,What is the cost of lies?
        Dialogue: 0,0:00:01.00,0:00:05.00,Draw,,0,0,0,,{\\p1}m 0 0 l 100 0 100 100 0 100{\\p0}
        """
        let cues = SubtitleParser.parse(data: Data(ass.utf8), fileExtension: "ass")
        #expect(cues.count == 2)
        let track = SubtitleTrack(id: "t1", title: "双语", language: "双语", format: "ass", cues: cues, sourceName: "test")
        let combined = track.activeText(at: 2.5)
        #expect(combined == "谎言的代价是什么\nWhat is the cost of lies?")
    }
}

@Suite("API Response Parsers")
struct APIParserTests {
    @Test func `parses PanSou merged response filtering quark`() {
        let json = """
        {
          "code": 200,
          "data": {
            "merged_by_type": {
              "quark": [
                {"note": "示例电影 2026 4K HDR", "url": "https://pan.quark.cn/s/q123", "password": "abcd"}
              ],
              "baidu": [
                {"note": "其他网盘", "url": "https://pan.baidu.com/s/b999"}
              ]
            }
          }
        }
        """
        let quarkOnly = SearchAggregator.parsePanSouResponse(data: Data(json.utf8), sourceName: "测试源", onlyQuark: true)
        #expect(quarkOnly.count == 1)
        #expect(quarkOnly[0].provider == .quark)
        #expect(quarkOnly[0].passcode == "abcd")
        #expect(quarkOnly[0].qualityTags.contains("4K"))

        let creds = SearchAggregator.parseCredentialPair("admin:my:pass123")
        #expect(creds?.username == "admin")
        #expect(creds?.password == "my:pass123")
        #expect(SearchAggregator.parseCredentialPair("eyJhbGciOiJIUzI1NiJ9.token") == nil)
    }

    @Test func `parses dandanplay comments json`() {
        let json = """
        {
          "comments": [
            {"cid": 1, "p": "8.25,1,16777215,user", "m": "好看"}
          ]
        }
        """
        let comments = DanmakuService.parseCommentsResponse(data: Data(json.utf8))
        #expect(comments.count == 1)
        #expect(comments[0].timeSeconds == 8.25)
        #expect(comments[0].text == "好看")
    }

    @Test func `picks bilingual subtitle before chinese and matches episode`() {
        let items = [
            SubtitleSearchResult(id: "1", title: "Chernobyl.S01E01.eng", language: "English", format: "srt", downloadURL: nil, fileID: 1, sourceName: "OpenSubtitles", hearingImpaired: false),
            SubtitleSearchResult(id: "2", title: "切尔诺贝利.S01E01.简体中文", language: "中文", format: "ass", downloadURL: nil, fileID: 2, sourceName: "射手网", hearingImpaired: false),
            SubtitleSearchResult(id: "3", title: "切尔诺贝利.S01E01.中英双语", language: "双语", format: "ass", downloadURL: nil, fileID: 3, sourceName: "射手网", hearingImpaired: false),
            SubtitleSearchResult(id: "4", title: "切尔诺贝利.S01E02.中英双语", language: "双语", format: "ass", downloadURL: nil, fileID: 4, sourceName: "射手网", hearingImpaired: false)
        ]
        let bilingual = SubtitleService.pickBestSubtitle(from: items, episodeNumber: 1, preferBilingual: true)
        #expect(bilingual?.result.id == "3")
        #expect(bilingual?.label == "中英双语字幕")

        let zhOnly = SubtitleService.pickBestSubtitle(from: items, episodeNumber: 1, preferBilingual: false)
        #expect(zhOnly?.result.id == "2")
    }

    @Test func `wrong episode subtitle is never auto picked`() {
        let wrongOnly = [
            SubtitleSearchResult(id: "4", title: "切尔诺贝利.S01E02.中英双语", language: "双语", format: "ass", downloadURL: nil, fileID: 4, sourceName: "射手网", hearingImpaired: false)
        ]
        #expect(SubtitleService.pickBestSubtitle(from: wrongOnly, episodeNumber: 1, preferBilingual: true) == nil)
        #expect(SubtitleService.rankedSubtitles(from: wrongOnly, episodeNumber: 1, preferBilingual: true).isEmpty)
        // Unnumbered pack titles stay eligible.
        let pack = [
            SubtitleSearchResult(id: "5", title: "切尔诺贝利.全集.中英双语", language: "双语", format: "ass", downloadURL: nil, fileID: 5, sourceName: "射手网", hearingImpaired: false)
        ]
        #expect(SubtitleService.pickBestSubtitle(from: pack, episodeNumber: 1, preferBilingual: true)?.result.id == "5")
    }

    @Test func `picks matching danmaku drama and episode`() throws {
        let animes = [
            DanmakuSearchAnime(id: 1, title: "核灾后的切尔诺贝利 (2019)【综艺】from 360", typeDescription: nil, imageURL: nil, episodes: [
                DanmakuSearchEpisode(id: 101, title: "【qq】第1集")
            ]),
            DanmakuSearchAnime(id: 2, title: "切尔诺贝利 (2019)【电视剧】from 360", typeDescription: nil, imageURL: nil, episodes: [
                DanmakuSearchEpisode(id: 201, title: "【qq】第1集"),
                DanmakuSearchEpisode(id: 202, title: "【qq】第2集")
            ])
        ]
        let anime = try #require(DanmakuService.pickBestAnime(from: animes, targetTitle: "切尔诺贝利", year: 2019, preferSeries: true))
        #expect(anime.id == 2)
        let ep = DanmakuService.pickBestEpisode(from: anime.episodes, episodeNumber: 2)
        #expect(ep?.id == 202)
        // Missing higher episode must not silently load episode 1
        #expect(DanmakuService.pickBestEpisode(from: anime.episodes, episodeNumber: 9) == nil)
        #expect(DanmakuService.episodeNumber(in: "Show_S01E08_2025.mkv") == 8)
        #expect(DanmakuService.episodeNumber(in: "2025") == nil)
    }

    @Test func `extracts douban user id from url and cookie`() {
        #expect(DoubanService.extractUserID(from: "https://movie.douban.com/people/12345678/wish") == "12345678")
        #expect(DoubanService.extractUserID(from: "my_douban_id") == "my_douban_id")
        #expect(DoubanService.extractDBCL2UserID(from: "bid=xyz; dbcl2=\"98765432:abcdef\"; ck=123") == "98765432")
    }

    @Test func `parses douban rexxar interests json for all statuses`() {
        let json = """
        {
          "total": 1,
          "interests": [
            {
              "comment": "满分神作",
              "create_time": "2026-10-01 22:00:00",
              "rating": {"value": 5},
              "subject": {
                "id": "35000001",
                "title": "示例电影",
                "year": "2026",
                "type": "movie",
                "rating": {"value": 8.7},
                "genres": ["科幻"],
                "pic": {"large": "https://img.example.com/poster.jpg"}
              }
            }
          ]
        }
        """
        let parsed = DoubanService.parseRexxarInterestsJSON(data: Data(json.utf8), status: .watched)
        #expect(parsed.total == 1)
        #expect(parsed.entries.count == 1)
        #expect(parsed.entries[0].status == .watched)
        #expect(parsed.entries[0].item.title == "示例电影")
        #expect(parsed.entries[0].item.rating == 8.7)
        #expect(parsed.entries[0].userRating == 10.0)
        #expect(parsed.entries[0].comment == "满分神作")
    }

    @Test func `prefers Douban item status field over fallback`() {
        let json = """
        {
          "total": 1,
          "interests": [
            {
              "status": "mark",
              "subject": {"id": "1", "title": "想看电影", "type": "movie"}
            }
          ]
        }
        """
        let parsed = DoubanService.parseRexxarInterestsJSON(data: Data(json.utf8), fallbackStatus: .watching)
        #expect(parsed.entries.count == 1)
        #expect(parsed.entries[0].status == .wish)
        #expect(parsed.rawCount == 1)
    }

    @Test func `migrates legacy doubanWishList state safely`() throws {
        let legacyJSON = """
        {
          "doubanWishList": [
            {
              "id": "douban-1",
              "title": "旧版想看",
              "kind": "movie",
              "overview": "test",
              "genres": [],
              "qualityTags": [],
              "sourceLines": [],
              "isDemo": false,
              "paletteSeed": {"primaryHex": "#111111", "secondaryHex": "#000000", "accentHex": "#F59E0B"}
            }
          ]
        }
        """
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(legacyJSON.utf8))
        #expect(state.doubanEntries.count == 1)
        #expect(state.doubanEntries[0].status == .wish)
        #expect(state.doubanEntries[0].item.title == "旧版想看")
    }

    @Test func `merges iCloud state keeping newest history and unioning sources`() {
        let demoItem = MediaItem(
            id: "sync-test-1",
            title: "测试影片",
            kind: .movie,
            overview: "desc",
            genres: [],
            qualityTags: [],
            sourceLines: [],
            paletteSeed: PaletteSeed.cinemaPresets[0]
        )
        var local = PersistedState()
        local.watchHistory = [
            WatchRecord(id: demoItem.id, item: demoItem, positionSeconds: 120, durationSeconds: 1000, lastWatchedAt: Date(timeIntervalSince1970: 200))
        ]
        local.settings.searchSources = [
            SearchSourceConfig(name: "源A", baseURL: "https://a.example.com", type: .panSou)
        ]

        var remote = PersistedState()
        remote.watchHistory = [
            WatchRecord(id: demoItem.id, item: demoItem, positionSeconds: 600, durationSeconds: 1000, lastWatchedAt: Date(timeIntervalSince1970: 500))
        ]
        remote.settings.searchSources = [
            SearchSourceConfig(name: "源B", baseURL: "https://b.example.com", type: .cmsJSON)
        ]

        let merged = ICloudSyncService.merge(local: local, remote: remote)
        #expect(merged.watchHistory.count == 1)
        #expect(merged.watchHistory[0].positionSeconds == 600)
        #expect(merged.settings.searchSources.count == 2)
    }

    @Test func `iCloud merge preserves Douban status progression and decodes future enums tolerantly`() throws {
        let item = MediaItem(
            id: "douban-12345",
            title: "测试剧",
            kind: .series,
            overview: "",
            genres: [],
            qualityTags: [],
            sourceLines: [],
            paletteSeed: PaletteSeed.cinemaPresets[0]
        )
        var local = PersistedState()
        local.doubanEntries = [DoubanEntry(status: .wish, item: item, markedDateText: "2026-01-01")]
        var remote = PersistedState()
        remote.doubanEntries = [DoubanEntry(status: .watched, item: item, userRating: 9.0, markedDateText: "2026-02-01")]

        let merged = ICloudSyncService.merge(local: local, remote: remote)
        #expect(merged.doubanEntries.count == 1)
        #expect(merged.doubanEntries[0].status == .watched)
        #expect(merged.doubanEntries[0].userRating == 9.0)

        // Future unknown enum value in settings must not abort state decoding
        let futureJSON = """
        {
          "settings": {
            "appearance": "futureOLED",
            "accentTheme": "futureGold"
          },
          "favorites": [
            {"id": "corrupt-missing-title"},
            {"id": "ok-1", "title": "正常影片"}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(PersistedState.self, from: Data(futureJSON.utf8))
        #expect(decoded.settings.appearance == .system)
        #expect(decoded.settings.accentTheme == .warmOrange)
        #expect(decoded.favorites.count == 1)
        #expect(decoded.favorites[0].id == "ok-1")
    }

    @Test func `decodes older DanmakuConfig and SubtitleConfig defaulting to autoNoKey`() throws {
        let dm = try JSONDecoder().decode(DanmakuConfig.self, from: Data("{}".utf8))
        let sb = try JSONDecoder().decode(SubtitleConfig.self, from: Data("{}".utf8))
        #expect(dm.mode == .autoNoKey)
        #expect(sb.mode == .autoNoKey)
    }

    @Test func `parses douban hot movie and tv collections`() {
        let movieJSON = """
        {
          "subject_collection_items": [
            {
              "id": "100",
              "title": "热门电影",
              "year": "2026",
              "rating": {"value": 8.4},
              "cover": {"url": "https://img9.doubanio.com/view/photo/m.jpg"},
              "card_subtitle": "2026 / 剧情"
            }
          ]
        }
        """
        let tvJSON = """
        {
          "subject_collection_items": [
            {
              "id": "200",
              "title": "热门剧集",
              "year": "2026",
              "rating": {"value": 0},
              "pic": {"large": "https://img3.doubanio.com/view/photo/tv.jpg"},
              "card_subtitle": "2026 / 古装"
            }
          ]
        }
        """
        let movies = DoubanService.parseHotCollectionJSON(data: Data(movieJSON.utf8), isTV: false)
        let tv = DoubanService.parseHotCollectionJSON(data: Data(tvJSON.utf8), isTV: true)
        #expect(movies.count == 1 && movies[0].rating == 8.4 && movies[0].posterURL == "https://img9.doubanio.com/view/photo/m.jpg")
        #expect(tv.count == 1 && tv[0].rating == nil && tv[0].kind == .series && tv[0].posterURL == "https://img3.doubanio.com/view/photo/tv.jpg")
    }

    @Test func `extracts douban subject id and parses detail intro`() {
        #expect(DoubanService.extractSubjectID(from: "douban-hot-movie-37854570") == "37854570")
        #expect(DoubanService.extractSubjectID(from: "douban-hot-tv-37069655") == "37069655")
        #expect(DoubanService.extractSubjectID(from: "douban-35000001") == "35000001")
        #expect(DoubanService.extractSubjectID(from: "tmdb-movie-12345") == nil)

        let detailJSON = """
        {
          "id": "37854570",
          "title": "以他人之名",
          "original_title": "En nombre de otro",
          "year": "2026",
          "rating": {"value": 8.1},
          "genres": ["剧情", "悬疑"],
          "card_subtitle": "2026 / 西班牙 / 剧情 悬疑",
          "intro": "  故事发生在一场全面大停电中。  "
        }
        """
        let detail = DoubanService.parseSubjectDetailJSON(data: Data(detailJSON.utf8), fallbackID: "37854570")
        #expect(detail?.intro == "故事发生在一场全面大停电中。")
        #expect(detail?.originalTitle == "En nombre de otro")
        #expect(detail?.genres == ["剧情", "悬疑"])
        #expect(detail?.year == 2026)
        #expect(detail?.rating == 8.1)
    }

    @Test func `auto-imports pansou cms multiline and json source configs`() {
        let singleLocal = SearchSourceImporter.parse("http://127.0.0.1:8888")
        #expect(singleLocal.count == 1)
        #expect(singleLocal[0].name == "本地搜索服务")
        #expect(singleLocal[0].type == .panSou)

        let multi = SearchSourceImporter.parse("""
        https://example.com/api.php/provide/vod/
        http://127.0.0.1:8888
        https://example.com/api.php/provide/vod
        """)
        #expect(multi.count == 2)
        #expect(multi[0].type == .cmsJSON)
        #expect(multi[1].type == .panSou)

        let jsonConfig = """
        {
          "sites": [
            {"name": "测试CMS", "api": "https://cms.example.com/api.php/provide/vod"}
          ]
        }
        """
        let fromJSON = SearchSourceImporter.parse(jsonConfig)
        #expect(fromJSON.count == 1)
        #expect(fromJSON[0].name == "测试CMS")
        #expect(fromJSON[0].type == .cmsJSON)
    }

    @Test func `detects 115 and 123 cloud providers and decodes legacy models safely`() throws {
        #expect(TitleParser.detectProvider(from: "https://115.com/s/sw3abc") == .drive115)
        #expect(TitleParser.detectProvider(from: "https://www.123pan.com/s/xyz.html") == .drive123)
        #expect(TitleParser.detectProvider(from: "https://pan.quark.cn/s/abc123") == .quark)

        let legacyLineJSON = """
        {
          "id": "l1",
          "title": "测试线路",
          "sourceName": "源A",
          "provider": "quark",
          "qualityTags": ["4K"],
          "episodes": []
        }
        """
        let line = try JSONDecoder().decode(MediaSourceLine.self, from: Data(legacyLineJSON.utf8))
        #expect(line.sharePwdID == nil)
        #expect(line.shareStoken == nil)

        let legacyDoubanJSON = """
        {
          "userID": "123456",
          "nickname": "测试用户",
          "wishCount": 10,
          "watchingCount": 2,
          "watchedCount": 5
        }
        """
        let profile = try JSONDecoder().decode(DoubanAccountProfile.self, from: Data(legacyDoubanJSON.utf8))
        #expect(profile.avatarURL == nil)
        #expect(profile.nickname == "测试用户")
    }

    @Test func `decodes xml entities without double unescaping amp`() {
        let xml = """
        <i><d p="12.5,1,25,16777215,0,0,0,0">A &amp;lt; B &amp; C</d></i>
        """
        let comments = DanmakuXMLParser.parse(data: Data(xml.utf8))
        #expect(comments.count == 1)
        #expect(comments[0].text == "A &lt; B & C")
    }

    @Test func `pushes and pulls iCloud backup roundtrip cleanly`() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lightsout-icloud-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var config = ICloudSyncConfig()
        config.customFolderPath = tmpDir.path
        config.includeSecrets = true

        var state = PersistedState()
        state.settings.doubanUserID = "987654"
        state.settings.recentSearches = ["测试影片"]

        let service = ICloudSyncService()
        _ = try service.push(localState: state, localSecrets: ["tmdb_api_key": "demo-key"], config: config)

        let pulled = try service.pull(config: config)
        #expect(pulled.remoteState.settings.doubanUserID == "987654")
        #expect(pulled.remoteState.settings.recentSearches == ["测试影片"])
        #expect(pulled.remoteSecrets?["tmdb_api_key"] == "demo-key")
    }

    @Test func `logout tombstone blocks secret and profile resurrection`() {
        let combined = ICloudSyncService.combineSecrets(
            localSecrets: [:],
            remoteSecrets: ["douban_cookie": "old-cookie", "tmdb_api_key": "k"],
            remap: [:],
            revoked: ["douban_cookie"]
        )
        #expect(combined["douban_cookie"] == nil)
        #expect(combined["tmdb_api_key"] == "k")

        var local = PersistedState()
        local.revokedSecretKeys = ["douban_cookie": 200]
        var remote = PersistedState()
        remote.revokedSecretKeys = ["douban_cookie": 100, "quark_cookie": 50]
        let merged = ICloudSyncService.merge(local: local, remote: remote)
        #expect(merged.revokedSecretKeys["douban_cookie"] == 200)
        #expect(merged.revokedSecretKeys["quark_cookie"] == 50)
        #expect(merged.doubanProfile == nil)
    }

    @Test func `iCloud sync preserves remote secrets and merges API endpoints`() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lightsout-icloud-preserve-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let remoteMetaID = UUID()
        let remoteSubID = UUID()
        var remoteState = PersistedState()
        remoteState.settings.metadataMode = .tmdb
        remoteState.settings.metadataEndpoints = [
            CustomEndpointConfig(id: remoteMetaID, name: "TMDB", baseURL: "https://api.themoviedb.org/3/", kind: "tmdb", isEnabled: true)
        ]
        remoteState.settings.subtitle.mode = .manual
        remoteState.settings.subtitle.endpoints = [
            CustomEndpointConfig(id: remoteSubID, name: "射手网", baseURL: "https://api.assrt.net/v1", kind: "assrt", isEnabled: true)
        ]
        remoteState.settings.searchSources = [
            SearchSourceConfig(name: "主源", baseURL: "https://search.example.com/", type: .panSou, authToken: "tok-123")
        ]

        var pushConfig = ICloudSyncConfig()
        pushConfig.customFolderPath = tmpDir.path
        pushConfig.includeSecrets = true

        let service = ICloudSyncService()
        _ = try service.push(
            localState: remoteState,
            localSecrets: [
                "ep_\(remoteMetaID.uuidString)_key": "tmdb-secret",
                "ep_\(remoteSubID.uuidString)_key": "assrt-secret"
            ],
            config: pushConfig
        )

        // Fresh install device: includeSecrets == false, empty endpoints, same search source without trailing slash / token
        let localMetaID = UUID()
        var localState = PersistedState()
        localState.settings.metadataEndpoints = [
            CustomEndpointConfig(id: localMetaID, name: "TMDB", baseURL: "https://api.themoviedb.org/3", kind: "tmdb", isEnabled: true)
        ]
        localState.settings.searchSources = [
            SearchSourceConfig(name: "主源", baseURL: "https://search.example.com", type: .panSou, authToken: "")
        ]

        var freshConfig = ICloudSyncConfig()
        freshConfig.customFolderPath = tmpDir.path
        freshConfig.includeSecrets = false

        let synced = try service.sync(localState: localState, localSecrets: [:], config: freshConfig)
        #expect(synced.mergedState.settings.metadataEndpoints.count == 1)
        #expect(synced.mergedState.settings.subtitle.endpoints.count == 1)
        #expect(synced.mergedState.settings.subtitle.mode == .manual)
        #expect(synced.mergedState.settings.searchSources.count == 1)
        #expect(synced.mergedState.settings.searchSources[0].authToken == "tok-123")
        #expect(synced.mergedSecrets == nil) // Not imported when includeSecrets == false

        // Remote secrets MUST still exist in cloud backup!
        let summary = try service.peek(config: freshConfig)
        #expect(summary.hasSecrets)
        #expect(summary.secretCount >= 2)
        #expect(summary.endpointCount == 2)
        #expect(summary.searchSourceCount == 1)

        // Now enable includeSecrets on the fresh device and verify UUID key remap works!
        freshConfig.includeSecrets = true
        let syncedWithSecrets = try service.sync(localState: localState, localSecrets: [:], config: freshConfig)
        #expect(syncedWithSecrets.mergedSecrets?["ep_\(localMetaID.uuidString)_key"] == "tmdb-secret")
        #expect(syncedWithSecrets.mergedSecrets?["ep_\(remoteSubID.uuidString)_key"] == "assrt-secret")

        // Push with includeSecrets == false MUST NOT wipe existing remote secrets
        freshConfig.includeSecrets = false
        _ = try service.push(localState: localState, localSecrets: [:], config: freshConfig)
        let afterPushSummary = try service.peek(config: freshConfig)
        #expect(afterPushSummary.hasSecrets)
    }

    @Test func `iCloud sync refuses to overwrite corrupt remote backup`() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lightsout-icloud-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let fileURL = tmpDir.appendingPathComponent(ICloudSyncService.stateFileName)
        let garbage = Data("not valid json {{{".utf8)
        try garbage.write(to: fileURL)

        var config = ICloudSyncConfig()
        config.customFolderPath = tmpDir.path
        let service = ICloudSyncService()
        #expect(throws: ICloudSyncError.self) {
            _ = try service.sync(localState: PersistedState(), localSecrets: [:], config: config)
        }
        // Corrupt file must stay untouched rather than silently wiped
        #expect((try Data(contentsOf: fileURL)) == garbage)
    }

    @Test func `parses github release json and compares semver cleanly`() {
        #expect(UpdateChecker.isVersion("v1.5.0", newerThan: "1.4.0"))
        #expect(UpdateChecker.isVersion("1.4.1", newerThan: "1.4.0"))
        #expect(UpdateChecker.isVersion("1.5.0", newerThan: "1.5.0-beta.1"))
        #expect(!UpdateChecker.isVersion("1.5.0-beta.1", newerThan: "1.5.0"))
        #expect(!UpdateChecker.isVersion("v1.4.0", newerThan: "1.4.0"))
        #expect(!UpdateChecker.isVersion("1.3.9", newerThan: "1.4.0"))

        let json = """
        {
          "tag_name": "v1.5.0",
          "name": "关灯 v1.5.0",
          "body": "优化搜索与播放体验",
          "html_url": "https://github.com/limoest/LightsOut/releases/tag/v1.5.0",
          "assets": [
            {"name": "关灯-v1.5.0-arm64.dmg", "browser_download_url": "https://github.com/limoest/LightsOut/releases/download/v1.5.0/app.dmg"}
          ]
        }
        """
        let release = UpdateChecker.parseReleaseJSON(data: Data(json.utf8))
        #expect(release?.version == "1.5.0")
        #expect(release?.dmgDownloadURL == "https://github.com/limoest/LightsOut/releases/download/v1.5.0/app.dmg")

        #expect(UpdateChecker.parseTag(fromRedirectLocation: "https://github.com/limoest/LightsOut/releases/tag/v1.4.0") == "v1.4.0")
        #expect(UpdateChecker.parseTag(fromRedirectLocation: "https://github.com/limoest/LightsOut/releases") == nil)
        let html = #"<a href="/limoest/LightsOut/releases/download/v1.5.0/LightsOut-v1.5.0-arm64.dmg">dmg</a>"#
        #expect(UpdateChecker.parseDMGURL(fromExpandedAssetsHTML: html) == "https://github.com/limoest/LightsOut/releases/download/v1.5.0/LightsOut-v1.5.0-arm64.dmg")
    }
}

@Suite("StableID")
struct StableIDTests {
    @Test func `matches known FNV-1a 64 test vectors`() {
        // FNV 官方测试向量：结果只取决于输入，跨启动 / 跨设备必须一致
        #expect(StableID.hexDigest("") == "cbf29ce484222325")
        #expect(StableID.hexDigest("a") == "af63dc4c8601ec8c")
        #expect(StableID.hexDigest("foobar") == "85944171f73967e8")
    }

    @Test func `same input always yields same id`() {
        let path = "/Users/test/Movies/流浪地球2.mkv"
        #expect(StableID.stableID(prefix: "local-item", value: path)
            == StableID.stableID(prefix: "local-item", value: path))
        #expect(StableID.stableID(prefix: "local-item", value: path).hasPrefix("local-item-"))
    }

    @Test func `different inputs yield different ids`() {
        #expect(StableID.stableID(prefix: "local-item", value: "/a/movie.mkv")
            != StableID.stableID(prefix: "local-item", value: "/b/movie.mkv"))
        #expect(StableID.stableID(prefix: "ps", value: "https://pan.quark.cn/s/aaa")
            != StableID.stableID(prefix: "ps", value: "https://pan.quark.cn/s/bbb"))
    }

    @Test func `empty value and empty prefix are handled`() {
        #expect(StableID.stableID(prefix: "local-item", value: "") == "local-item-cbf29ce484222325")
        #expect(StableID.stableID(prefix: "", value: "foobar") == "85944171f73967e8")
    }

    @Test func `components avoid concatenation ambiguity`() {
        #expect(StableID.stableID(prefix: "ps", components: ["ab", "c"])
            != StableID.stableID(prefix: "ps", components: ["a", "bc"]))
        #expect(StableID.stableID(prefix: "ps", components: ["源", "https://example.com"])
            == StableID.stableID(prefix: "ps", components: ["源", "https://example.com"]))
    }

    @Test @MainActor func `cookie domain matching uses suffix not substring`() {
        #expect(WebLoginSessionCleaner.cookieDomain(".quark.cn", matches: "quark.cn"))
        #expect(WebLoginSessionCleaner.cookieDomain("pan.quark.cn", matches: "quark.cn"))
        #expect(!WebLoginSessionCleaner.cookieDomain("evilquark.cn", matches: "quark.cn"))
        #expect(!WebLoginSessionCleaner.cookieDomain("quark.cn.evil.com", matches: "quark.cn"))
        #expect(!WebLoginSessionCleaner.cookieDomain("pan.quark.cn", matches: ""))
    }

    @Test func `unicode and long inputs stay deterministic and distinct`() {
        let title = "流浪地球2 · 2023 · 4K HDR 杜比视界"
        #expect(StableID.hexDigest(title) == StableID.hexDigest(title))
        #expect(StableID.hexDigest(title).count == 16)
        #expect(StableID.hexDigest(title) != StableID.hexDigest(title + " "))
        let long = String(repeating: "关灯", count: 5000)
        #expect(StableID.hexDigest(long) == StableID.hexDigest(long))
        #expect(StableID.hexDigest(long) != StableID.hexDigest(long + "关"))
    }

    @Test func `prefix separates namespaces and digest is lowercase hex`() {
        let value = "https://pan.quark.cn/s/abc123"
        #expect(StableID.stableID(prefix: "ps", value: value)
            != StableID.stableID(prefix: "cms", value: value))
        let digest = StableID.hexDigest(value)
        #expect(digest.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    @Test func `empty components differ from missing components`() {
        #expect(StableID.stableID(prefix: "ps", components: [])
            != StableID.stableID(prefix: "ps", components: [""]))
        #expect(StableID.stableID(prefix: "ps", components: ["a", ""])
            != StableID.stableID(prefix: "ps", components: ["a"]))
        // Components are length-prefixed, so they never alias the raw value.
        #expect(StableID.stableID(prefix: "ps", components: ["only"])
            != StableID.stableID(prefix: "ps", value: "only"))
    }
}

@Suite("Resume Position")
struct ResumePositionTests {
    @Test @MainActor func `finished at ninety five percent or under a minute left`() {
        // >= 95% watched counts as finished.
        #expect(AppStore.isFinished(positionSeconds: 950, durationSeconds: 1000))
        #expect(AppStore.isFinished(positionSeconds: 6840, durationSeconds: 7200))
        // Under a minute left counts as finished even below 95%.
        #expect(AppStore.isFinished(positionSeconds: 945, durationSeconds: 1000))
        #expect(AppStore.isFinished(positionSeconds: 941, durationSeconds: 1000))
    }

    @Test @MainActor func `not finished before the thresholds`() {
        #expect(!AppStore.isFinished(positionSeconds: 940, durationSeconds: 1000)) // 94%, exactly 60s left
        #expect(!AppStore.isFinished(positionSeconds: 6839, durationSeconds: 7200))
        #expect(!AppStore.isFinished(positionSeconds: 600, durationSeconds: 7200))
    }

    @Test @MainActor func `degenerate durations and positions never finish`() {
        #expect(!AppStore.isFinished(positionSeconds: 100, durationSeconds: 0))
        #expect(!AppStore.isFinished(positionSeconds: 100, durationSeconds: -5))
        #expect(!AppStore.isFinished(positionSeconds: 0, durationSeconds: 1000))
        #expect(!AppStore.isFinished(positionSeconds: 5, durationSeconds: 6))
    }

    @Test @MainActor func `episode number parsing for cross-line resume`() {
        #expect(AppStore.episodeNumber(in: "第12集") == 12)
        #expect(AppStore.episodeNumber(in: "第 3 话") == 3)
        #expect(AppStore.episodeNumber(in: "EP08") == 8)
        #expect(AppStore.episodeNumber(in: "E3") == 3)
        #expect(AppStore.episodeNumber(in: "12") == 12)
        #expect(AppStore.episodeNumber(in: "幕后花絮") == nil)
        #expect(AppStore.episodeNumber(in: "第0集") == nil)
        #expect(AppStore.episodeNumber(in: "") == nil)
    }
}

@Suite("Search Ranking")
struct SearchRankingTests {
    private func result(
        title: String,
        cleanTitle: String,
        shareURL: String? = nil,
        provider: CloudDriveProvider = .baidu,
        sourceName: String = "源A",
        qualityTags: [String] = [],
        year: Int? = nil
    ) -> NetdiskResult {
        NetdiskResult(
            id: "\(sourceName)-\(title)-\(year.map(String.init) ?? "unknown")",
            title: title,
            cleanTitle: cleanTitle,
            shareURL: shareURL,
            directPlayURL: nil,
            passcode: nil,
            provider: provider,
            sourceName: sourceName,
            qualityTags: qualityTags,
            sizeText: nil,
            updatedAtText: nil,
            posterURL: nil,
            year: year,
            overview: nil,
            rawEpisodes: []
        )
    }

    @Test func `exact title outranks merely related 4K quark result`() {
        let exact = result(title: "三体", cleanTitle: "三体", year: 2023)
        let related = result(
            title: "三体解说全集 4K HDR 杜比原画",
            cleanTitle: "三体解说全集",
            provider: .quark,
            qualityTags: ["4K", "HDR", "杜比", "原画", "全集"],
            year: 2023
        )
        #expect(
            SearchAggregator.score(exact, keyword: "三体")
                > SearchAggregator.score(related, keyword: "三体")
        )
    }

    @Test func `query year boosts matching year above unknown and mismatched`() {
        let matching = result(title: "三体", cleanTitle: "三体", year: 2023)
        let unknown = result(title: "三体", cleanTitle: "三体")
        let mismatched = result(title: "三体", cleanTitle: "三体", year: 1999)
        let keyword = "三体 2023"
        #expect(SearchAggregator.score(matching, keyword: keyword)
            > SearchAggregator.score(unknown, keyword: keyword))
        #expect(SearchAggregator.score(unknown, keyword: keyword)
            > SearchAggregator.score(mismatched, keyword: keyword))
    }

    @Test func `same title different years are never merged`() {
        let remake = result(title: "三体", cleanTitle: "三体", year: 2023)
        let original = result(title: "三体", cleanTitle: "三体", year: 1999)
        #expect(SearchAggregator.deduplicated([remake, original]).count == 2)
    }

    @Test func `duplicate share URL and duplicate title year source merge`() {
        let first = result(title: "三体", cleanTitle: "三体", shareURL: "https://pan.quark.cn/s/abc/", qualityTags: ["4K"], year: 2023)
        var sameLink = result(title: "三体 4K HDR", cleanTitle: "三体", shareURL: "https://pan.quark.cn/s/abc", sourceName: "源B", qualityTags: ["HDR"], year: 2023)
        sameLink.passcode = "k9p2"
        let merged = SearchAggregator.deduplicated([first, sameLink])
        #expect(merged.count == 1)
        #expect(merged[0].passcode == "k9p2")
        #expect(merged[0].qualityTags.contains("4K"))
        #expect(merged[0].qualityTags.contains("HDR"))

        let noLink = result(title: "三体", cleanTitle: "三体", year: 2023)
        let noLinkAgain = result(title: "三体", cleanTitle: "三体", year: 2023)
        #expect(SearchAggregator.deduplicated([noLink, noLinkAgain]).count == 1)
    }
}

@Suite("Danmaku Lane Math")
struct DanmakuLaneMathTests {
    @Test func `empty lane admits immediately`() {
        let required = DanmakuCanvasView.requiredEntryTime(
            after: nil, followerSpeed: 100, canvasWidth: 1000
        )
        #expect(required == -.infinity)
    }

    @Test func `slower follower waits for leader tail plus gap`() {
        // Leader entered at t=10, 200pt wide at 100pt/s: tail clears the
        // right edge (+28pt gap) at 10 + 228/100 = 12.28.
        let leader = DanmakuCanvasView.ScrollLaneState(
            lastEntryTime: 10, lastWidth: 200, lastSpeed: 100
        )
        let required = DanmakuCanvasView.requiredEntryTime(
            after: leader, followerSpeed: 50, canvasWidth: 1000
        )
        #expect(abs(required - 12.28) < 0.001)
    }

    @Test func `faster follower needs extra headway to avoid rear-ending`() {
        // Leader 100pt at 50pt/s exits tail-first at (1000+100)/50 = 22.
        // A 100pt/s follower entering at T has its head at
        // 1000 - 100*(22-T) then; keeping >=28pt from the left edge
        // gives T = 22 - 972/100 = 12.28, far later than the naive
        // tail-clear time of (100+28)/50 = 2.56.
        let leader = DanmakuCanvasView.ScrollLaneState(
            lastEntryTime: 0, lastWidth: 100, lastSpeed: 50
        )
        let required = DanmakuCanvasView.requiredEntryTime(
            after: leader, followerSpeed: 100, canvasWidth: 1000
        )
        #expect(abs(required - 12.28) < 0.001)
        #expect(required > 2.56)
    }

    @Test func `equal speed follower only waits for tail clearance`() {
        let leader = DanmakuCanvasView.ScrollLaneState(
            lastEntryTime: 5, lastWidth: 172, lastSpeed: 100
        )
        let required = DanmakuCanvasView.requiredEntryTime(
            after: leader, followerSpeed: 100, canvasWidth: 800
        )
        #expect(abs(required - 7.0) < 0.001)
    }
}

@Suite("Tracking Type Filter")
struct TrackingTypeFilterTests {
    private typealias TypeFilter = TrackingView.TypeFilter

    private func item(
        _ id: String,
        kind: MediaKind,
        genres: [String] = [],
        rating: Double? = nil
    ) -> MediaItem {
        MediaItem(id: id, title: id, kind: kind, rating: rating, genres: genres)
    }

    @Test func `douban movie and series kinds map directly`() {
        #expect(TypeFilter.category(for: item("m", kind: .movie, genres: ["剧情"])) == .movie)
        #expect(TypeFilter.category(for: item("s", kind: .series, genres: ["剧情"])) == .series)
        // Desktop-HTML fallback entries carry no genres at all.
        #expect(TypeFilter.category(for: item("bare", kind: .movie)) == .movie)
    }

    @Test func `documentary anime and variety derive from douban genres`() {
        // Douban stores these as kind .movie/.series plus a genre tag.
        #expect(TypeFilter.category(for: item("doc-film", kind: .movie, genres: ["纪录片"])) == .documentary)
        #expect(TypeFilter.category(for: item("doc-series", kind: .series, genres: ["纪录片", "自然"])) == .documentary)
        #expect(TypeFilter.category(for: item("anime-film", kind: .movie, genres: ["动画", "奇幻"])) == .anime)
        #expect(TypeFilter.category(for: item("anime-series", kind: .series, genres: ["动画"])) == .anime)
        #expect(TypeFilter.category(for: item("show", kind: .series, genres: ["真人秀"])) == .variety)
        #expect(TypeFilter.category(for: item("talk", kind: .series, genres: ["脱口秀"])) == .variety)
    }

    @Test func `explicit kind wins even without genres`() {
        #expect(TypeFilter.category(for: item("d", kind: .documentary)) == .documentary)
        #expect(TypeFilter.category(for: item("a", kind: .anime)) == .anime)
        #expect(TypeFilter.category(for: item("v", kind: .variety)) == .variety)
    }

    @Test func `genre category is exclusive so it leaves movie and series`() {
        let doc = item("doc", kind: .movie, genres: ["纪录片"])
        #expect(TypeFilter.documentary.matches(doc))
        #expect(!TypeFilter.movie.matches(doc))
        #expect(TypeFilter.all.matches(doc))
    }

    @Test func `local files only appear under all`() {
        let file = item("f", kind: .file)
        #expect(TypeFilter.category(for: file) == nil)
        #expect(TypeFilter.all.matches(file))
        #expect(!TypeFilter.movie.matches(file))
    }

    @Test func `filtering preserves the existing sort order`() {
        // Pre-sorted by rating desc, as the view hands it over.
        let sorted = [
            item("doc-high", kind: .movie, genres: ["纪录片"], rating: 9.5),
            item("film", kind: .movie, genres: ["剧情"], rating: 9.0),
            item("doc-low", kind: .series, genres: ["纪录片"], rating: 8.0)
        ]
        let docs = TypeFilter.documentary.filtering(sorted) { $0 }
        #expect(docs.map(\.id) == ["doc-high", "doc-low"])
        #expect(TypeFilter.all.filtering(sorted) { $0 }.map(\.id) == sorted.map(\.id))
        #expect(TypeFilter.anime.filtering(sorted) { $0 }.isEmpty)
    }

    @Test func `counts partition the tab and add up to all`() {
        let items = [
            item("m1", kind: .movie, genres: ["剧情"]),
            item("m2", kind: .movie),
            item("s1", kind: .series, genres: ["悬疑"]),
            item("d1", kind: .series, genres: ["纪录片"]),
            item("a1", kind: .series, genres: ["动画"]),
            item("v1", kind: .series, genres: ["真人秀"])
        ]
        let counts = TypeFilter.counts(for: items)
        #expect(counts[.all] == 6)
        #expect(counts[.movie] == 2)
        #expect(counts[.series] == 1)
        #expect(counts[.documentary] == 1)
        #expect(counts[.anime] == 1)
        #expect(counts[.variety] == 1)
        let categoryTotal = TypeFilter.allCases
            .filter { $0 != .all }
            .reduce(0) { $0 + (counts[$1] ?? 0) }
        #expect(categoryTotal == counts[.all])
        #expect(TypeFilter.counts(for: [])[.all] == 0)
    }
}

// MARK: - Douban mark / unmark writes (pure logic only, no real writes)

@Suite("DoubanMark")
struct DoubanMarkTests {
    /// Asserts `body` throws exactly `expected` (DoubanError is Equatable).
    private func expectDoubanError(
        _ expected: DoubanError,
        _ body: () throws -> Void
    ) {
        do {
            try body()
            Issue.record("expected \(expected), but nothing was thrown")
        } catch let error as DoubanError {
            #expect(error == expected)
        } catch {
            Issue.record("expected \(expected), got \(error)")
        }
    }

    private func expectNoThrow(_ body: () throws -> Void) {
        do {
            try body()
        } catch {
            Issue.record("expected success, got \(error)")
        }
    }

    @Test func `extracts ck from cookie header variants`() {
        #expect(DoubanService.extractCK(from: "bid=xyz; ck=abc123; dbcl2=\"1:x\"") == "abc123")
        #expect(DoubanService.extractCK(from: "ck=\"quoted-value\"") == "quoted-value")
        #expect(DoubanService.extractCK(from: "  ck = spaced  ; bid=xyz") == "spaced")
        #expect(DoubanService.extractCK(from: "ck=first; ck=second") == "first")
        #expect(DoubanService.extractCK(from: "ck=; ck=later") == "later")
        #expect(DoubanService.extractCK(from: "ck=a=b=c") == "a=b=c")
        // A ck= hiding inside another quoted value is not the real ck.
        #expect(DoubanService.extractCK(from: "dbcl2=\"123:abc;ck=fake\"; ck=real") == "real")
        #expect(DoubanService.extractCK(from: "dbcl2=\"123:abc;ck=fake\"") == nil)
    }

    @Test func `missing or empty ck yields nil`() {
        #expect(DoubanService.extractCK(from: "") == nil)
        #expect(DoubanService.extractCK(from: "bid=xyz; dbcl2=\"98765432:abcdef\"") == nil)
        #expect(DoubanService.extractCK(from: "ck=") == nil)
        #expect(DoubanService.extractCK(from: "ck=\"\"") == nil)
        #expect(DoubanService.extractCK(from: "ckx=abc; xck=def") == nil)
    }

    @Test func `mark request carries only ck in the body`() throws {
        let cookie = "bid=xyz; ck=abc def; dbcl2=\"98765432:abcdef\""
        let req = try DoubanService.markRequest(
            subjectID: "35000001",
            isTV: false,
            action: .mark(.watched),
            cookie: cookie
        )
        #expect(req.httpMethod == "POST")
        #expect(
            req.url?.absoluteString
                == "https://m.douban.com/rexxar/api/v2/movie/35000001/done?for_mobile=1"
        )
        #expect(
            req.value(forHTTPHeaderField: "Referer")
                == "https://m.douban.com/movie/subject/35000001/"
        )
        #expect(req.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(
            req.value(forHTTPHeaderField: "Content-Type")
                == "application/x-www-form-urlencoded"
        )
        #expect(req.value(forHTTPHeaderField: "User-Agent")?.contains("iPhone") == true)
        #expect(req.value(forHTTPHeaderField: "Cookie") == cookie)
        let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
        #expect(body == "ck=abc%20def")
        // Rating / comment / tags must be omitted, never sent empty.
        #expect(!body.contains("rating"))
        #expect(!body.contains("comment"))
        #expect(!body.contains("tags"))
    }

    @Test func `mark request carries existing rating comment tags back`() throws {
        let req = try DoubanService.markRequest(
            subjectID: "35000001",
            isTV: false,
            action: .mark(.watched),
            cookie: "ck=a=b=c",
            preserve: DoubanService.MarkPreservation(
                userRating: 8, comment: "好 片", tags: ["科幻", "经典"]
            )
        )
        let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
        // ck containing '=' must be percent-encoded, not break fields.
        #expect(body.hasPrefix("ck=a%3Db%3Dc"))
        #expect(body.contains("rating=4"))
        #expect(body.contains("comment=%E5%A5%BD%20%E7%89%87"))
        #expect(body.contains("tags="))
        // Unmark sends ck only even when preservation values exist.
        let unmark = try DoubanService.markRequest(
            subjectID: "35000001",
            isTV: false,
            action: .unmark,
            cookie: "ck=abc",
            preserve: DoubanService.MarkPreservation(
                userRating: 8, comment: "x", tags: ["y"]
            )
        )
        #expect(String(decoding: unmark.httpBody ?? Data(), as: UTF8.self) == "ck=abc")
    }

    @Test func `hot list numeric title without id is not a subject id`() {
        let json = #"{"subject_collection_items":[{"title":"1917","year":2019}]}"#
        let items = DoubanService.parseHotCollectionJSON(data: Data(json.utf8), isTV: false)
        #expect(items.count == 1)
        #expect(DoubanService.extractSubjectID(from: items[0].id) == nil)
    }

    @Test func `parses interest tags in all shapes`() {
        #expect(DoubanService.parseTags([" 科幻 ", "经典"]) == ["科幻", "经典"])
        #expect(DoubanService.parseTags([["name": "科幻"], ["name": ""]]) == ["科幻"])
        #expect(DoubanService.parseTags("科幻 经典") == ["科幻", "经典"])
        #expect(DoubanService.parseTags(nil).isEmpty)
    }

    @Test func `mark request maps statuses and tv unmark`() throws {
        let cookie = "ck=abc"
        let cases: [(DoubanMarkAction, String)] = [
            (.mark(.wish), "mark"),
            (.mark(.watching), "doing"),
            (.mark(.watched), "done"),
            (.unmark, "unmark")
        ]
        for (action, segment) in cases {
            let req = try DoubanService.markRequest(
                subjectID: "37069655",
                isTV: true,
                action: action,
                cookie: cookie
            )
            #expect(
                req.url?.absoluteString
                    == "https://m.douban.com/rexxar/api/v2/tv/37069655/\(segment)?for_mobile=1"
            )
            #expect(
                req.value(forHTTPHeaderField: "Referer")
                    == "https://m.douban.com/tv/subject/37069655/"
            )
        }
        #expect(DoubanMarkAction.mark(.wish).targetStatus == .wish)
        #expect(DoubanMarkAction.unmark.targetStatus == nil)
    }

    @Test func `mark request refuses missing ck and non-numeric id`() {
        expectDoubanError(.incompleteLogin) {
            _ = try DoubanService.markRequest(
                subjectID: "35000001",
                isTV: false,
                action: .mark(.wish),
                cookie: "bid=xyz; dbcl2=\"98765432:abcdef\""
            )
        }
        expectDoubanError(.invalidSubjectID) {
            _ = try DoubanService.markRequest(
                subjectID: "sub-abc",
                isTV: false,
                action: .unmark,
                cookie: "ck=abc"
            )
        }
        #expect(DoubanService.extractSubjectID(from: "douban-sub-abc") == nil)
        #expect(DoubanService.extractSubjectID(from: "douban-123abc") == nil)
        #expect(DoubanService.normalizedItemID(subjectID: "123") == "douban-123")
    }

    @Test func `entries after mark changes status preserving rating and comment`() {
        let hotItem = MediaItem(id: "douban-hot-tv-200", title: "热门剧集", kind: .series)
        let existing = DoubanEntry(
            status: .wish,
            item: MediaItem(
                id: "douban-hot-tv-200",
                title: "热门剧集",
                kind: .series,
                overview: "来自豆瓣「想看」，点击搜索。"
            ),
            userRating: 9.0,
            comment: "好看",
            markedDateText: "2026-01-01 10:00:00"
        )
        let other = DoubanEntry(
            status: .watched,
            item: MediaItem(id: "douban-300", title: "别的片", kind: .movie)
        )
        let updated = DoubanService.entriesAfterMark(
            [existing, other],
            item: hotItem,
            subjectID: "200",
            target: .watched
        )
        #expect(updated.count == 2)
        #expect(updated[0].status == .watched)
        #expect(updated[0].item.id == "douban-200")
        #expect(updated[0].userRating == 9.0)
        #expect(updated[0].comment == "好看")
        #expect(updated[0].markedDateText == "2026-01-01 10:00:00")
        #expect(updated[0].item.overview.contains("来自豆瓣「看过」"))
        #expect(updated[1].item.id == "douban-300")
    }

    @Test func `entries after mark inserts new and unmark removes`() {
        let hotItem = MediaItem(id: "douban-hot-movie-100", title: "热门电影", kind: .movie)
        let other = DoubanEntry(
            status: .wish,
            item: MediaItem(id: "douban-300", title: "别的片", kind: .movie)
        )
        let inserted = DoubanService.entriesAfterMark(
            [other],
            item: hotItem,
            subjectID: "100",
            target: .wish,
            markedDateText: "2026-12-24 16:00:00"
        )
        #expect(inserted.count == 2)
        #expect(inserted[0].item.id == "douban-100")
        #expect(inserted[0].status == .wish)
        #expect(inserted[0].markedDateText == "2026-12-24 16:00:00")

        let removed = DoubanService.entriesAfterMark(
            inserted,
            item: hotItem,
            subjectID: "100",
            target: nil
        )
        #expect(removed.map(\.item.id) == ["douban-300"])

        // Duplicate entries for one subject collapse to the first.
        let duplicate = DoubanEntry(
            status: .watching,
            item: MediaItem(id: "douban-100", title: "热门电影", kind: .movie)
        )
        let collapsed = DoubanService.entriesAfterMark(
            [inserted[0], duplicate],
            item: hotItem,
            subjectID: "100",
            target: .watching
        )
        #expect(collapsed.count == 1)
        #expect(collapsed[0].status == .watching)
    }

    @Test func `verification matches target status or absence`() {
        let entries = [
            DoubanEntry(
                status: .watched,
                item: MediaItem(id: "douban-100", title: "甲", kind: .movie)
            )
        ]
        #expect(DoubanService.verificationMatches(entries: entries, subjectID: "100", target: .watched))
        #expect(!DoubanService.verificationMatches(entries: entries, subjectID: "100", target: .wish))
        #expect(!DoubanService.verificationMatches(entries: entries, subjectID: "100", target: nil))
        #expect(DoubanService.verificationMatches(entries: [], subjectID: "100", target: nil))
        #expect(!DoubanService.verificationMatches(entries: [], subjectID: "100", target: .wish))
    }

    @Test func `mark response accepts success shapes`() {
        let subjectURL = URL(string: "https://m.douban.com/rexxar/api/v2/movie/100/done?for_mobile=1")
        expectNoThrow {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data(#"{"id":"1","status":"done","subject":{"id":"100"}}"#.utf8),
                finalURL: subjectURL
            )
        }
        expectNoThrow {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data(#"{"code":0,"msg":"success"}"#.utf8),
                finalURL: subjectURL
            )
        }
        expectNoThrow {
            try DoubanService.validateMarkResponse(
                statusCode: 204,
                data: Data(),
                finalURL: subjectURL
            )
        }
    }

    @Test func `mark response rejects verification login and html pages`() {
        expectDoubanError(.verificationRequired) {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data("<html><body>sec.douban.com 有异常请求从你的 IP 发出</body></html>".utf8),
                finalURL: URL(string: "https://sec.douban.com/captcha")
            )
        }
        expectDoubanError(.authExpired) {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data("<html><body>登录豆瓣</body></html>".utf8),
                finalURL: URL(string: "https://accounts.douban.com/passport/login")
            )
        }
        expectDoubanError(.authExpired) {
            try DoubanService.validateMarkResponse(
                statusCode: 401,
                data: Data(#"{"msg":"need_login"}"#.utf8),
                finalURL: nil
            )
        }
        expectDoubanError(.verificationRequired) {
            try DoubanService.validateMarkResponse(
                statusCode: 403,
                data: Data(),
                finalURL: nil
            )
        }
        // A plain 200 HTML page is never a mark confirmation.
        expectDoubanError(.markRejected("豆瓣返回了网页，没确认标记成功")) {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data("<html><body>出错了</body></html>".utf8),
                finalURL: URL(string: "https://m.douban.com/movie/subject/100/")
            )
        }
    }

    @Test func `mark response rejects error code and message shapes`() {
        expectDoubanError(.authExpired) {
            try DoubanService.validateMarkResponse(
                statusCode: 400,
                data: Data(#"{"msg":"invalid_credencial","code":106}"#.utf8),
                finalURL: nil
            )
        }
        expectDoubanError(.markRejected("已经标记过了")) {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data(#"{"code":1001,"msg":"已经标记过了"}"#.utf8),
                finalURL: nil
            )
        }
        expectDoubanError(.markRejected("参数不对")) {
            try DoubanService.validateMarkResponse(
                statusCode: 200,
                data: Data(#"{"message":"参数不对"}"#.utf8),
                finalURL: nil
            )
        }
        expectDoubanError(.markRejected("HTTP 500")) {
            try DoubanService.validateMarkResponse(
                statusCode: 500,
                data: Data("server error".utf8),
                finalURL: nil
            )
        }
    }

    @Test func `strict interests payload validation`() {
        #expect(DoubanService.isValidRexxarInterestsPayload(
            data: Data(#"{"total":0,"interests":[]}"#.utf8)
        ))
        #expect(!DoubanService.isValidRexxarInterestsPayload(
            data: Data("<html><body>登录豆瓣</body></html>".utf8)
        ))
        #expect(!DoubanService.isValidRexxarInterestsPayload(
            data: Data(#"{"msg":"invalid_credencial"}"#.utf8)
        ))
    }
}
