/// Everything the floating HUD says, in one place so the wording stays consistent.
public enum HUDMessage {
    public static let linkCopied = "✓ Link copied"
    public static let shareCopied = "✓ Share URL copied"
    public static let aiCopied = "✓ Copied for AI paste"
    public static let imageCopied = "✓ Image copied"
    public static let linkReady = "Link ready in SampleImages"
    public static let uploadFailed = "⚠ Upload failed: retry"
    public static let stillUploading = "Still uploading…"
    public static let refreshFailed = "Couldn't refresh the link: check your connection"
    public static let shareFailed = "Couldn't share it: check your connection"
    public static let deletedOnWeb = "This capture was deleted on the web."
    public static let signInToCopy = "Sign in again to copy links."
    public static let signInForLink = "Sign in to upload: the link will be in SampleImages"
    public static let verifyForLink = "Verify your email to upload: the link will be in SampleImages"
    public static let stillUploadingLink = "Still uploading: the link will be in SampleImages"
    public static let uploadingWillCopy = "Uploading… the link will be copied when it's done"
    public static let dropUploadingSeveral = "Uploading… the links will be copied when they're done"
    public static let onlyImages = "Only images can be uploaded"
    public static let linksReady = "Links ready in SampleImages"
    public static let downloadFailed = "Couldn't download that image"
    public static func linksCopied(_ n: Int) -> String { n == 1 ? linkCopied : "✓ \(n) links copied" }
}

extension CaptureEngine {
    /// The messages under their old name, so call sites read `CaptureEngine.HUDMessage.…`.
    public typealias HUDMessage = CaptureCore.HUDMessage
}
