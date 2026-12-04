using System.Collections.Specialized;
using Avalonia;
using Avalonia.Layout;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Markup.Xaml;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using ThreeDsTwoApple.Launcher.App.ViewModels;
using ThreeDsTwoApple.Launcher.Core.Localization;

namespace ThreeDsTwoApple.Launcher.App.Views;

public partial class MainWindow : Window
{
    private bool _shutdownInProgress;
    private bool _closeAllowed;

    public MainWindow()
    {
        AvaloniaXamlLoader.Load(this);
        Opened += OnOpened;
    }

    private MainViewModel? ViewModel => DataContext as MainViewModel;

    /// <summary>
    /// Closing the launcher while a Deploy is running must not leave a background
    /// 3dsrecomp/clang/lld/devpush/plumesign process behind: cancel the pipeline, wait for
    /// it to unwind (ProcessRunner kills the running stage's process tree), force-kill any
    /// tree still tracked, and only then let the window close.
    /// </summary>
    protected override void OnClosing(WindowClosingEventArgs e)
    {
        base.OnClosing(e);
        if (_closeAllowed || ViewModel is not { } viewModel || !viewModel.HasActiveWork)
        {
            return;
        }
        e.Cancel = true;
        if (_shutdownInProgress)
        {
            return;
        }
        _shutdownInProgress = true;
        _ = ShutdownThenCloseAsync(viewModel);
    }

    private async Task ShutdownThenCloseAsync(MainViewModel viewModel)
    {
        try
        {
            await viewModel.ShutdownAsync(TimeSpan.FromSeconds(12));
        }
        catch (Exception exception)
        {
            viewModel.Log("shutdown cleanup failed: " + exception.Message);
        }
        finally
        {
            _closeAllowed = true;
            Close();
        }
    }

    private void OnOpened(object? sender, EventArgs e)
    {
        if (ViewModel is { } viewModel)
        {
            viewModel.ExportLogRequested += OnExportLogRequested;
            viewModel.BrowseExportDestinationRequested += OnBrowseExportDestinationRequested;
            viewModel.TexturePackImportRequested += OnTexturePackImportRequested;
            viewModel.UpdateImportRequested += OnUpdateImportRequested;
            viewModel.DlcImportRequested += OnDlcImportRequested;
            viewModel.CheatImportRequested += OnCheatImportRequested;
            viewModel.CheatPushConfirmationRequested += OnCheatPushConfirmationRequested;
            viewModel.SkinImportRequested += OnSkinImportRequested;
            viewModel.FontImportRequested += OnFontImportRequested;
            viewModel.LauncherAssetsPushConfirmationRequested += OnLauncherAssetsPushConfirmationRequested;
            ((INotifyCollectionChanged)viewModel.LogLines).CollectionChanged += (_, _) => ScrollLogToEnd();
        }
        ScrollLogToEnd();
    }

    private void ScrollLogToEnd()
    {
        Dispatcher.UIThread.Post(() =>
        {
            foreach (var name in new[] { "LogList", "DiagnosticsLogList" })
            {
                if (this.FindControl<ListBox>(name) is { } logList && logList.ItemCount > 0)
                {
                    logList.ScrollIntoView(logList.ItemCount - 1);
                }
            }
        });
    }

    private async void BrowseImportClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            await PickImportAsync();
        }
        catch (Exception exception)
        {
            ViewModel?.Log("file picker failed: " + exception.Message);
        }
    }

    /// <summary>
    /// One Library Import picker: decrypted ROMs (.3ds/.cci/.ncch/.cxi, multi-select)
    /// and portable .32a build packages. The view-model dispatches by extension.
    /// </summary>
    private async Task PickImportAsync()
    {
        if (ViewModel is not { } viewModel)
        {
            return;
        }
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = viewModel.L.LibraryImportTitle,
            AllowMultiple = true,
            FileTypeFilter = new[]
            {
                new FilePickerFileType("3DS ROM or 3ds2apple build package")
                {
                    Patterns = new[] { "*.3ds", "*.cci", "*.ncch", "*.cxi", "*.cia", "*.32a" },
                },
                new FilePickerFileType("3DS ROM") { Patterns = new[] { "*.3ds", "*.cci", "*.ncch", "*.cxi", "*.cia" } },
                new FilePickerFileType("3ds2apple build package") { Patterns = new[] { "*.32a" } },
                FilePickerFileTypes.All,
            },
        });
        var paths = files.Select(file => file.TryGetLocalPath()).Where(path => !string.IsNullOrWhiteSpace(path)).Select(path => path!).ToList();
        if (paths.Count == 0)
        {
            return;
        }
        await viewModel.ImportSelectionAsync(paths);
    }

    /// <summary>Export dialog "Choose…": a folder for .32a, a save file for the unsigned IPA.</summary>
    /// <summary>Library update: choose a decrypted update .cia for an existing base game.</summary>
    private async void OnUpdateImportRequested(GameRow row)
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
            {
                Title = viewModel.L.UpdateImportTitle,
                AllowMultiple = false,
                FileTypeFilter = new[]
                {
                    new FilePickerFileType("Decrypted update CIA") { Patterns = new[] { "*.cia" } },
                    FilePickerFileTypes.All,
                },
            });
            if (files.Count > 0 && files[0].TryGetLocalPath() is { } path)
            {
                await viewModel.ImportUpdateAsync(row, path);
            }
        }
        catch (Exception exception)
        {
            ViewModel?.Log("update picker failed: " + exception.Message);
        }
    }

    /// <summary>Library DLC: pick one decrypted DLC CIA for the game's card.</summary>
    private async void OnDlcImportRequested(GameRow row)
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
            {
                Title = viewModel.L.DlcImportTitle,
                AllowMultiple = false,
                FileTypeFilter = new[]
                {
                    new FilePickerFileType("Decrypted DLC CIA") { Patterns = new[] { "*.cia" } },
                    FilePickerFileTypes.All,
                },
            });
            if (files.Count > 0 && files[0].TryGetLocalPath() is { } path)
            {
                await viewModel.ImportDlcAsync(row, path);
            }
        }
        catch (Exception exception)
        {
            ViewModel?.Log("DLC picker failed: " + exception.Message);
        }
    }

    /// <summary>
    /// Library texture pack: ONE entry point. The user picks the source kind (folder or
    /// .zip) in a small dialog, then the native picker; the pre-flight validation and the
    /// final import happen in the view model, so a bad pack fails with a clear error while
    /// the previous pack (and its context-menu Remove item) stays untouched.
    /// </summary>
    private async void OnTexturePackImportRequested(GameRow row)
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var kind = await ChooseTexturePackSourceAsync(viewModel);
            if (kind is null)
            {
                return;
            }
            string? path = null;
            if (kind == "zip")
            {
                var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
                {
                    Title = viewModel.L.TextureImportChooseZip,
                    AllowMultiple = false,
                    FileTypeFilter = new[]
                    {
                        new FilePickerFileType("Texture pack (.zip)") { Patterns = new[] { "*.zip" } },
                        FilePickerFileTypes.All,
                    },
                });
                path = files.Count > 0 ? files[0].TryGetLocalPath() : null;
            }
            else
            {
                var folders = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions
                {
                    Title = viewModel.L.TextureImportChooseFolder,
                    AllowMultiple = false,
                });
                path = folders.Count > 0 ? folders[0].TryGetLocalPath() : null;
            }
            if (!string.IsNullOrWhiteSpace(path))
            {
                await viewModel.ImportTexturePackAsync(row, path);
            }
        }
        catch (Exception exception)
        {
            ViewModel?.Log("texture pack picker failed: " + exception.Message);
        }
    }

    /// <summary>Library cheats: pick one .txt; ask before replacing a stored file.</summary>
    private async void OnCheatImportRequested(GameRow row)
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
            {
                Title = Loc.T("library.cheats.importTitle"),
                AllowMultiple = false,
                FileTypeFilter = new[]
                {
                    new FilePickerFileType(Loc.T("library.cheats.fileFilter")) { Patterns = new[] { "*.txt" } },
                    FilePickerFileTypes.All,
                },
            });
            if (files.Count == 0 || files[0].TryGetLocalPath() is not { } path)
            {
                return;
            }
            if (viewModel.GameHasCheats(row))
            {
                var replace = await ConfirmAsync(
                    Loc.T("library.cheats.overwriteTitle"),
                    Loc.T("library.cheats.overwriteBody", row.TitleID),
                    Loc.T("library.cheats.overwriteConfirm"));
                if (!replace)
                {
                    return;
                }
            }
            await viewModel.ImportCheatsAsync(row, path);
        }
        catch (Exception exception)
        {
            ViewModel?.Log("cheat file picker failed: " + exception.Message);
        }
    }

    /// <summary>Ask before the deploy overwrites Documents/Cheats/&lt;TITLEID&gt;.txt on the phone.</summary>
    private Task<bool> OnCheatPushConfirmationRequested(int cheatGames) =>
        ConfirmAsync(
            Loc.T("deploy.cheats.overwriteTitle"),
            Loc.T("deploy.cheats.overwriteBody", cheatGames),
            Loc.T("deploy.cheats.overwriteConfirm"));

    /// <summary>Library skin import: pick .manicskin/.deltaskin, confirm replacing a pending skin.</summary>
    private async void OnSkinImportRequested()
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
            {
                Title = Loc.T("library.assets.skin.importTitle"),
                AllowMultiple = false,
                FileTypeFilter = new[]
                {
                    new FilePickerFileType(Loc.T("library.assets.skin.filter")) { Patterns = new[] { "*.manicskin", "*.deltaskin" } },
                    FilePickerFileTypes.All,
                },
            });
            if (files.Count == 0 || files[0].TryGetLocalPath() is not { } path)
            {
                return;
            }
            if (viewModel.HasPendingSkin)
            {
                var pending = viewModel.PendingSkinFileName ?? "?";
                var replace = await ConfirmAsync(
                    Loc.T("library.assets.skin.overwriteTitle"),
                    Loc.T("library.assets.skin.overwriteBody", pending),
                    Loc.T("library.assets.skin.overwriteConfirm"));
                if (!replace)
                {
                    return;
                }
            }
            await viewModel.ImportSkinAsync(path);
        }
        catch (Exception exception)
        {
            ViewModel?.Log("skin file picker failed: " + exception.Message);
        }
    }

    /// <summary>Library font import: pick shared_font.bin, confirm replacing an imported font.</summary>
    private async void OnFontImportRequested()
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
            {
                Title = Loc.T("library.assets.font.importTitle"),
                AllowMultiple = false,
                FileTypeFilter = new[]
                {
                    new FilePickerFileType(Loc.T("library.assets.font.filter")) { Patterns = new[] { "shared_font.bin", "*.bin" } },
                    FilePickerFileTypes.All,
                },
            });
            if (files.Count == 0 || files[0].TryGetLocalPath() is not { } path)
            {
                return;
            }
            if (viewModel.HasLocalFont)
            {
                var replace = await ConfirmAsync(
                    Loc.T("library.assets.font.overwriteTitle"),
                    Loc.T("library.assets.font.overwriteBody"),
                    Loc.T("library.assets.font.overwriteConfirm"));
                if (!replace)
                {
                    return;
                }
            }
            await viewModel.ImportFontAsync(path);
        }
        catch (Exception exception)
        {
            ViewModel?.Log("font file picker failed: " + exception.Message);
        }
    }

    private Task<bool> OnLauncherAssetsPushConfirmationRequested(int pendingSkins, bool hasFont)
    {
        var message = pendingSkins > 0 && hasFont
            ? Loc.T("deploy.assets.overwriteBodyBoth", pendingSkins)
            : hasFont
                ? Loc.T("deploy.assets.overwriteBodyFont")
                : Loc.T("deploy.assets.overwriteBodySkin", pendingSkins);
        return ConfirmAsync(
            Loc.T("deploy.assets.overwriteTitle"),
            message,
            Loc.T("deploy.assets.overwriteConfirm"));
    }

    /// <summary>Small yes/no modal used by the cheat prompts.</summary>
    private async Task<bool> ConfirmAsync(string title, string message, string confirmLabel)
    {
        var dialog = new Window
        {
            Title = title,
            Width = 460,
            Height = 230,
            CanResize = false,
            ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
        };
        var confirmed = false;
        var confirm = new Button
        {
            Content = confirmLabel,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        confirm.Click += (_, _) => { confirmed = true; dialog.Close(); };
        var cancel = new Button
        {
            Content = Loc.T("library.export.cancel"),
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        cancel.Click += (_, _) => dialog.Close();
        dialog.Content = new StackPanel
        {
            Margin = new Thickness(18),
            Spacing = 10,
            Children =
            {
                new TextBlock
                {
                    Text = message,
                    TextWrapping = Avalonia.Media.TextWrapping.Wrap,
                },
                confirm,
                cancel,
            },
        };
        await dialog.ShowDialog(this);
        return confirmed;
    }

    /// <summary>Small source-kind chooser for the single "Import texture…" action.</summary>
    private async Task<string?> ChooseTexturePackSourceAsync(MainViewModel viewModel)
    {
        var dialog = new Window
        {
            Title = viewModel.L.TextureImportChooseTitle,
            Width = 380,
            Height = 230,
            CanResize = false,
            ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
        };
        string? choice = null;
        var folder = new Button
        {
            Content = viewModel.L.TextureImportChooseFolder,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        folder.Click += (_, _) => { choice = "folder"; dialog.Close(); };
        var zip = new Button
        {
            Content = viewModel.L.TextureImportChooseZip,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        zip.Click += (_, _) => { choice = "zip"; dialog.Close(); };
        var cancel = new Button
        {
            Content = viewModel.L.ExportCancel,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        cancel.Click += (_, _) => dialog.Close();
        dialog.Content = new StackPanel
        {
            Margin = new Thickness(18),
            Spacing = 10,
            Children =
            {
                new TextBlock
                {
                    Text = viewModel.L.TextureImportChooseTitle,
                    FontWeight = Avalonia.Media.FontWeight.SemiBold,
                    TextWrapping = Avalonia.Media.TextWrapping.Wrap,
                },
                folder,
                zip,
                cancel,
            },
        };
        await dialog.ShowDialog(this);
        return choice;
    }

    private async void OnBrowseExportDestinationRequested(bool isIpa)
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            if (isIpa)
            {
                var file = await StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
                {
                    Title = viewModel.ExportDestinationLabel,
                    SuggestedFileName = Path.GetFileName(viewModel.ExportDestination),
                    DefaultExtension = "ipa",
                    FileTypeChoices = new[]
                    {
                        new FilePickerFileType("Unsigned single-game IPA") { Patterns = new[] { "*.ipa" } },
                    },
                });
                if (file?.TryGetLocalPath() is { } path)
                {
                    viewModel.ExportDestination = path;
                }
            }
            else
            {
                var folders = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions
                {
                    Title = viewModel.ExportDestinationLabel,
                    AllowMultiple = false,
                });
                if (folders.Count > 0 && folders[0].TryGetLocalPath() is { } path)
                {
                    viewModel.ExportDestination = path;
                }
            }
        }
        catch (Exception exception)
        {
            ViewModel?.Log("export destination picker failed: " + exception.Message);
        }
    }

    private async void OnExportLogRequested()
    {
        try
        {
            if (ViewModel is not { } viewModel)
            {
                return;
            }
            var file = await StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
            {
                Title = viewModel.L.SettingsLogsExport,
                SuggestedFileName = "3ds2apple-launcher-log.txt",
                DefaultExtension = "txt",
                FileTypeChoices = new[] { new FilePickerFileType("Text log") { Patterns = new[] { "*.txt", "*.log" } } },
            });
            if (file?.TryGetLocalPath() is { } path)
            {
                viewModel.ExportLogTo(path);
            }
        }
        catch (Exception exception)
        {
            ViewModel?.Log("export log failed: " + exception.Message);
        }
    }
}
