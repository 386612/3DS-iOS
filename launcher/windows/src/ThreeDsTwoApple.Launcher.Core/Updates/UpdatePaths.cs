namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Directory/file layout of the launcher self-update under the portable data root.
/// The update cache is deliberately separate from the game <c>updates/</c> folder
/// (imported game update CIAs) so neither can be mistaken for the other:
///
///   &lt;dataRoot&gt;/launcher-updates/
///     settings.json              channel, skipped version, last check
///     cache/&lt;version&gt;/&lt;asset&gt;     verified release package + package.json metadata
///     staging/&lt;version&gt;/         extracted next version, validated before apply
///     apply-plan.json            pending apply/rollback plan (paths, backup, script)
///     apply-result.json          result written by the helper after the app exits
///     apply.log                  helper transcript (kept for support)
///     backup/&lt;version&gt;/          previous install kept for rollback
/// </summary>
public static class UpdatePaths
{
    public const string RootDirectoryName = "launcher-updates";

    public const string SettingsFileName = "settings.json";

    public const string CacheDirectoryName = "cache";

    public const string PackageMetadataFileName = "package.json";

    public const string StagingDirectoryName = "staging";

    public const string BackupDirectoryName = "backup";

    public const string ApplyPlanFileName = "apply-plan.json";

    public const string ApplyResultFileName = "apply-result.json";

    public const string ApplyLogFileName = "apply.log";

    public const string PartialSuffix = ".part";

    /// <summary>Default update root for this launch (&lt;portable data root&gt;/launcher-updates).</summary>
    public static string DefaultRoot() => Root(Portable.PortableLayout.Resolve().DataRoot);

    public static string Root(string dataRoot) => Path.Combine(dataRoot, RootDirectoryName);

    public static string SettingsFile(string root) => Path.Combine(root, SettingsFileName);

    public static string CacheDirectory(string root) => Path.Combine(root, CacheDirectoryName);

    public static string PackageDirectory(string root, SemanticVersion version) => Path.Combine(CacheDirectory(root), version.ToString());

    public static string PackageMetadataFile(string root, SemanticVersion version) =>
        Path.Combine(PackageDirectory(root, version), PackageMetadataFileName);

    public static string StagingDirectory(string root, SemanticVersion version) =>
        Path.Combine(root, StagingDirectoryName, version.ToString());

    public static string BackupDirectory(string root, SemanticVersion version) =>
        Path.Combine(root, BackupDirectoryName, version.ToString());

    public static string ApplyPlanFile(string root) => Path.Combine(root, ApplyPlanFileName);

    public static string ApplyResultFile(string root) => Path.Combine(root, ApplyResultFileName);

    public static string ApplyLogFile(string root) => Path.Combine(root, ApplyLogFileName);
}
