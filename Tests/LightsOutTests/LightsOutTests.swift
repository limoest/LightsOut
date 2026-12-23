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

    @Test func `parses season and episode numbers`() {
        let parsed = TitleParser.parse("三体.S01E08.1080p.WEB-DL.mp4")
        #expect(parsed.season == 1)
        #expect(parsed.episode == 8)
        #expect(parsed.qualityTags.contains("1080P"))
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
        let first = result(title: "三体", cleanTitle: "三体", shareURL: "https://pan.quark.cn/s/abc", year: 2023)
        let sameLink = result(title: "三体 4K", cleanTitle: "三体", shareURL: "https://pan.quark.cn/s/abc", sourceName: "源B", year: 2023)
        #expect(SearchAggregator.deduplicated([first, sameLink]).count == 1)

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
