using ThreeDsTwoApple.Launcher.Core.Cheats;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>0.5.2 launcher cheat import: file naming, Citra/Azahar validation and archive storage.</summary>
public sealed class LauncherCheatTests
{
    private const string Title = "0004000000197100";
    private const string EnglishName = "MONSTER HUNTER XX";

    private const string Sample = """
        * Example codes-Asuna
        [60fps]
        0088E584 EDD61A0C
        60D3A040 00000000
        B0D3A040 00000000
        006A34A0 42700000
        D2000000 00000000

        [Anti-aliasing off]
        *citra_enabled
        60D3A040 00000000
        B0D3A040 00000000
        DC000000 FFFA8470
        00000000 008F432A
        D2000000 00000000
        """;

    [Fact]
    public void ImportsValidFileIntoTitleIdAndEnglishNameFolder()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", Sample);

        var stored = CheatService.Import(temp.Path, Title, EnglishName, source, overwrite: false);

        Assert.Equal(Title, stored.TitleId);
        Assert.Equal(Title + ".txt", stored.FileName);
        Assert.Contains(Title + " - " + EnglishName, stored.FolderPath);
        Assert.EndsWith(Title + ".txt", stored.FilePath);
        Assert.Contains(Title + " - " + EnglishName, stored.FilePath);
        Assert.Equal(2, stored.CheatCount);
        Assert.Equal(10, stored.CodeLines);
        Assert.True(File.Exists(stored.FilePath));
        Assert.NotNull(CheatService.Find(temp.Path, Title.ToLowerInvariant()));
    }

    [Fact]
    public void RejectsFileNameThatDoesNotMatchTheCardTitleId()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, "0004000000000001.txt", Sample);

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_title_mismatch", error.Code);
        Assert.Contains(Title, error.Message);
    }

    [Theory]
    [InlineData("0004000000197100.dat")]
    [InlineData("not-a-title.txt")]
    [InlineData("000400000019710.txt")]
    [InlineData("00040000001971000.txt")]
    public void RejectsMalformedFileNames(string fileName)
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, fileName, Sample);

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_filename_invalid", error.Code);
    }

    [Fact]
    public void AcceptsLowercaseTitleIdMappingToTheCard()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title.ToLowerInvariant() + ".txt", Sample);

        var document = CheatService.ValidateSource(source, Title);
        Assert.Equal(2, document.CheatCount);
    }

    [Theory]
    [InlineData("")]
    [InlineData("* only a comment\n")]
    [InlineData("[empty name section]\n")]
    public void RejectsFilesWithNoUsableCheat(string text)
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", text);

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_no_entries", error.Code);
    }

    [Fact]
    public void RejectsBadCodeLineWithLineNumber()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", "[bad]\n0012345 00000001\n");

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_code_invalid", error.Code);
        Assert.Contains("Line 2", error.Message);
    }

    [Fact]
    public void RejectsCodeOutsideASection()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", "00123456 00000001\n");

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_code_outside_section", error.Code);
    }

    [Fact]
    public void RejectsUnclosedOrEmptySectionName()
    {
        using var temp = new TempDir();
        var closed = WriteSource(temp.Path, Title + ".txt", "[name\n00123456 00000001\n");
        var empty = WriteSource(temp.Path, Title + ".txt", "[]\n00123456 00000001\n");

        Assert.Equal("cheat_section_invalid", Assert.Throws<CheatException>(() => CheatService.ValidateSource(closed, Title)).Code);
        Assert.Equal("cheat_section_invalid", Assert.Throws<CheatException>(() => CheatService.ValidateSource(empty, Title)).Code);
    }

    [Fact]
    public void RejectsTooManyCheats()
    {
        using var temp = new TempDir();
        var text = new System.Text.StringBuilder();
        for (var index = 0; index <= CheatService.MaxCheats; index++)
        {
            text.Append("[cheat ").Append(index).Append("]\n00123456 00000001\n");
        }
        var source = WriteSource(temp.Path, Title + ".txt", text.ToString());

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_too_many_cheats", error.Code);
    }

    [Fact]
    public void RejectsTooManyLinesInOneCheat()
    {
        using var temp = new TempDir();
        var text = new System.Text.StringBuilder("[long]\n");
        for (var index = 0; index <= CheatService.MaxLinesPerCheat; index++)
        {
            text.Append("00123456 00000001\n");
        }
        var source = WriteSource(temp.Path, Title + ".txt", text.ToString());

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_too_many_lines", error.Code);
    }

    [Fact]
    public void RejectsFileLargerThan256KiB()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", new string('x', CheatService.MaxFileBytes + 1));

        var error = Assert.Throws<CheatException>(() => CheatService.ValidateSource(source, Title));
        Assert.Equal("cheat_file_too_large", error.Code);
    }

    [Fact]
    public void DoesNotOverwriteAnImportedFileWithoutPermission()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", Sample);
        CheatService.Import(temp.Path, Title, EnglishName, source, overwrite: false);

        var error = Assert.Throws<CheatException>(() => CheatService.Import(temp.Path, Title, EnglishName, source, overwrite: false));
        Assert.Equal("cheat_already_imported", error.Code);
    }

    [Fact]
    public void OverwriteReplacesTheFileAndOldDisplayNameFolder()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", Sample);
        var first = CheatService.Import(temp.Path, Title, "Old English Name", source, overwrite: false);

        var replacement = "[replacement]\n00123456 00000001\n";
        var source2 = WriteSource(temp.Path, Title + ".txt", replacement);
        var second = CheatService.Import(temp.Path, Title, EnglishName, source2, overwrite: true);

        Assert.False(Directory.Exists(first.FolderPath));
        Assert.True(Directory.Exists(second.FolderPath));
        Assert.Equal(1, second.CheatCount);
        Assert.Equal(1, second.CodeLines);
        Assert.Single(Directory.EnumerateDirectories(CheatService.RootFor(temp.Path), Title + " - *", SearchOption.TopDirectoryOnly));
    }

    [Fact]
    public void RemoveDeletesTheArchiveFolderAndFindReturnsNull()
    {
        using var temp = new TempDir();
        var source = WriteSource(temp.Path, Title + ".txt", Sample);
        var stored = CheatService.Import(temp.Path, Title, EnglishName, source, overwrite: false);

        Assert.True(CheatService.Remove(temp.Path, Title));
        Assert.False(Directory.Exists(stored.FolderPath));
        Assert.Null(CheatService.Find(temp.Path, Title));
        Assert.False(CheatService.Remove(temp.Path, Title));
    }

    [Fact]
    public async Task PushPlanCarriesTheStoredCheatToDocumentsCheats()
    {
        using var temp = new TempDir();
        var rom = Path.Combine(temp.Path, "Example.cci");
        File.WriteAllBytes(rom, new byte[] { 0x4E, 0x43, 0x53, 0x44, 0, 0, 0, 0 });
        var source = WriteSource(temp.Path, Title + ".txt", Sample);
        var stored = CheatService.Import(temp.Path, Title, EnglishName, source, overwrite: false);

        var plan = await GamePushPlan.CreateAsync(
            Path.Combine(temp.Path, "staging"),
            Title,
            "Example Game",
            "CTR-P-EXMP",
            1,
            packPath: null,
            romPath: rom,
            cheatPath: stored.FilePath);

        Assert.True(plan.HasCheat);
        var cheatFile = Assert.Single(plan.Files, file => file.RemoteName.StartsWith("Cheats/", StringComparison.Ordinal));
        Assert.Equal("Documents/Cheats/" + Title + ".txt", cheatFile.RemotePath(plan.RemoteDirectory));
        Assert.Equal("Cheats/" + Title + ".txt", cheatFile.RemoteName);
        Assert.Equal(stored.Bytes, cheatFile.Bytes);
        Assert.Equal(stored.Sha256, cheatFile.Sha256);
    }

    [Fact]
    public async Task PushPlanWithoutCheatHasNoCheatEntry()
    {
        using var temp = new TempDir();
        var rom = Path.Combine(temp.Path, "Example.cci");
        File.WriteAllBytes(rom, new byte[] { 0x4E, 0x43, 0x53, 0x44, 0, 0, 0, 0 });

        var plan = await GamePushPlan.CreateAsync(
            Path.Combine(temp.Path, "staging"),
            Title,
            "Example Game",
            "CTR-P-EXMP",
            1,
            packPath: null,
            romPath: rom);

        Assert.False(plan.HasCheat);
        Assert.DoesNotContain(plan.Files, file => file.RemoteName.StartsWith("Cheats/", StringComparison.Ordinal));
    }

    [Fact]
    public void FolderNameSanitizesPathCharacters()
    {
        var folder = CheatService.FolderName(Title, "A/B:C*D");
        Assert.Equal(Title + " - A_B_C_D", folder);
        Assert.Equal(Title + " - Game", CheatService.FolderName(Title, "   "));
    }

    private static string WriteSource(string directory, string fileName, string text)
    {
        var path = Path.Combine(directory, fileName);
        File.WriteAllText(path, text);
        return path;
    }
}
