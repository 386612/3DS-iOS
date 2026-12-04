using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.VisualTree;
using Avalonia.Media.Imaging;
using Avalonia.Markup.Xaml;
using Avalonia.Threading;
using ThreeDsTwoApple.Launcher.App.ViewModels;
using ThreeDsTwoApple.Launcher.App.Views;
using ThreeDsTwoApple.Launcher.Core.Localization;

namespace ThreeDsTwoApple.Launcher.App;

public partial class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var viewModel = new MainViewModel();
            // Self-update: the helper script waits for this process to exit, so the view
            // model asks the app to close instead of ever replacing a running binary.
            viewModel.ShutdownRequested += () => desktop.Shutdown(0);
            desktop.MainWindow = new MainWindow { DataContext = viewModel };
            // Startup readiness self-check runs automatically; the status bar light turns green/red.
            var initialize = viewModel.InitializeAsync();
            if (desktop.Args?.Contains("--ui-smoke") == true)
            {
                // Dev-only: render at a chosen window width so QA can prove the Library
                // card/button rows do not overflow at the minimum window width.
                var smokeWidth = Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_WIDTH");
                if (double.TryParse(smokeWidth, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var width) && width >= 640)
                {
                    if (desktop.MainWindow is { } smokeWindow)
                    {
                        smokeWindow.MinWidth = Math.Min(smokeWindow.MinWidth, width);
                        smokeWindow.Width = width;
                    }
                }
                var view = Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_VIEW");
                if (string.Equals(view, "settings", StringComparison.OrdinalIgnoreCase))
                {
                    viewModel.OpenSettings();
                }
                else if (string.Equals(view, "deploy", StringComparison.OrdinalIgnoreCase))
                {
                    viewModel.ShowDeploy();
                }
                else if (string.Equals(view, "deploy-running", StringComparison.OrdinalIgnoreCase))
                {
                    viewModel.ShowDeploy();
                    viewModel.ShowDeployRunningForSmoke();
                }
                else if (string.Equals(view, "deploy-cancelled", StringComparison.OrdinalIgnoreCase))
                {
                    viewModel.ShowDeploy();
                    viewModel.ShowDeployCancelledForSmoke();
                }
                // Headless smoke run (CI/Xvfb): build the whole visual tree, render a few
                // frames, report and exit. Never used by the shipped launcher.
                // Dev-only knob: give a slow (local fixture / first-run) update check time to
                // finish before the screenshot is rendered. Defaults to the historical 2 s.
                var smokeDelay = 2000;
                if (int.TryParse(Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_DELAY_MS"), out var overrideDelay) && overrideDelay >= 100)
                {
                    smokeDelay = overrideDelay;
                }
                DispatcherTimer.RunOnce(
                    async () =>
                    {
                        try
                        {
                            await initialize;
                        }
                        catch (Exception)
                        {
                            // a failed probe must not block the smoke render
                        }
                        // Dev-only: switch the language through the same view-model setter a
                        // ComboBox pick uses AFTER the window is live, then render: the
                        // screenshot proves the language box keeps showing the selected
                        // language after a switch (task-20 L3).
                        // Dev-only deterministic Library rows so screenshots show real cards
                        // (including the Export/Remove row at the minimum window width).
                        var smokeFixture = Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_FIXTURE");
                        if (!string.IsNullOrWhiteSpace(smokeFixture))
                        {
                            viewModel.SeedDeveloperSmokeFixtures(smokeFixture);
                            await Task.Delay(200);
                        }
                        // 0.5.1 card rules: update and DLC imports must always report the same
                        // enabled state (one greyed while the other is clickable was the bug).
                        if (viewModel.Games.Count > 0)
                        {
                            var row = viewModel.Games[0];
                            var parity = row.ImportUpdateCommand.CanExecute(null) == row.ImportDlcCommand.CanExecute(null);
                            Console.Out.WriteLine("ui-smoke: update/DLC import rule parity " + (parity ? "OK" : "MISMATCH"));
                        }
                        // 0.5.3 optimization-level labels: values stay O1/O2/O3/Oz and O2 stays
                        // the default; only the dropdown labels change.
                        var optLabels = viewModel.AotOptLevelOptionLabels;
                        var optOk = viewModel.SelectedAotOptLevel == "O2"
                            && optLabels.Count == 4
                            && optLabels[0].Contains("O1", StringComparison.Ordinal)
                            && optLabels[1].Contains("O2", StringComparison.Ordinal)
                            && optLabels[2].Contains("O3", StringComparison.Ordinal)
                            && optLabels[3].Contains("Oz", StringComparison.Ordinal);
                        Console.Out.WriteLine("ui-smoke: optimization labels " + (optOk ? "OK" : "MISMATCH") + " [" + string.Join(" | ", optLabels) + "]");
                        if (string.Equals(Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_OPEN_MENU"), "1", StringComparison.Ordinal)
                            && desktop.MainWindow is { } menuWindow)
                        {
                            var card = menuWindow.GetVisualDescendants().OfType<Border>().FirstOrDefault(border => border.ContextMenu is not null);
                            if (card?.ContextMenu is { } menu)
                            {
                                menu.Open(card);
                                await Task.Delay(200);
                                foreach (var item in menu.Items.OfType<MenuItem>())
                                {
                                    Console.Out.WriteLine("ui-smoke: menu '" + item.Header + "' enabled=" + item.IsEnabled + " visible=" + item.IsVisible);
                                }
                            }
                            else
                            {
                                Console.Out.WriteLine("ui-smoke: context menu not found on a card");
                            }
                        }
                        if (string.Equals(Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_OPEN_EXPORT"), "1", StringComparison.Ordinal))
                        {
                            viewModel.OpenExportDialogForSmoke();
                            await Task.Delay(250);
                        }
                        var smokeLanguage = Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_LANGUAGE");
                        if (!string.IsNullOrWhiteSpace(smokeLanguage))
                        {
                            var preference = LanguageCatalog.ParsePreference(smokeLanguage);
                            var choice = viewModel.LanguageOptions.FirstOrDefault(option => option.Preference == preference);
                            if (choice is not null)
                            {
                                viewModel.SelectedLanguage = choice;
                                await Task.Delay(300);
                            }
                        }
                        var shot = Environment.GetEnvironmentVariable("THREEDS2APPLE_UI_SMOKE_SHOT");
                        if (!string.IsNullOrWhiteSpace(shot) && desktop.MainWindow is { } window && window.Bounds.Width > 0)
                        {
                            try
                            {
                                var size = new PixelSize(
                                    Math.Max(1, (int)Math.Ceiling(window.Bounds.Width)),
                                    Math.Max(1, (int)Math.Ceiling(window.Bounds.Height)));
                                using var bitmap = new RenderTargetBitmap(size, new Vector(96, 96));
                                bitmap.Render(window);
#pragma warning disable CS0618 // dev-only smoke screenshot; the replacement encoder API is not needed here
                                bitmap.Save(shot);
#pragma warning restore CS0618
                                Console.Out.WriteLine("ui-smoke: screenshot " + shot);
                            }
                            catch (Exception exception)
                            {
                                Console.Out.WriteLine("ui-smoke: screenshot failed: " + exception.Message);
                            }
                        }
                        Console.Out.WriteLine("ui-smoke: window created, XAML loaded and bindings evaluated");
                        Console.Out.Flush();
                        desktop.Shutdown(0);
                    },
                    TimeSpan.FromMilliseconds(smokeDelay));
            }
        }
        base.OnFrameworkInitializationCompleted();
    }
}