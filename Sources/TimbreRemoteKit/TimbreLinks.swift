import Foundation

/// Timbre's public pages, shared by the Mac app and the iPhone remote.
public enum TimbreLinks {
    /// Where to get Timbre for Mac.
    public static let website = URL(string: "https://frixylabs.github.io/timbre/")!
    public static let privacy = URL(string: "https://frixylabs.github.io/timbre/privacy.html")!
    public static let releases = URL(string: "https://github.com/frixylabs/timbre/releases")!
    /// GitHub's API for the newest release (no account, no cookies).
    public static let latestRelease = URL(string: "https://api.github.com/repos/frixylabs/timbre/releases/latest")!
}
