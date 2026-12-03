namespace ThreeDsTwoApple.Launcher.Core.Models;

/// <summary>
/// Shared rules for the optional per-game data imports (game update and DLC). Both
/// actions use the same availability gate and the same "import vs replace" label rule,
/// so the library card can never show one of them greyed while the other is clickable
/// for the same card state.
/// </summary>
public static class LibrarySideDataPolicy
{
    /// <summary>Both imports are available exactly while the launcher is idle; replacement is allowed.</summary>
    public static bool CanImport(bool isBusy) => !isBusy;

    /// <summary>Localization key for the action label: replace when data is already present.</summary>
    public static string ImportLabelKey(string kind, bool hasExisting) =>
        hasExisting ? "library." + kind + ".replace" : "library." + kind + ".import";
}
