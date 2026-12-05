import Foundation

/// The tools on this shelf, in the order they are shown. To add one, write its file in this folder and
/// add it here.
enum DeveloperShelf {
    static let tools: [Tool] = [
        JSONFormatter(), XMLFormatter(), DiffChecker(), Base64(), URLEncoder(), RegexTester(), JWTDecoder(), TimestampConverter(),
        HashGenerator(), PasswordGenerator(), UUIDGenerator(), CSVJSON(), YAMLJSON(), PlistJSON(), NumberBases(), CronExplainer(), CleanLinks(),
        LoremIpsum(), UnicodeInspector(),
    ]
}
