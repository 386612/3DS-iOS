namespace ThreeDsTwoApple.Launcher.App.ViewModels;

/// <summary>
/// One optimization-level dropdown entry. The build still receives <see cref="Value"/>
/// (O1/O2/O3/Oz); <see cref="Label"/> is display-only and never parsed back into a build flag.
/// </summary>
public sealed class AotOptLevelOption : ObservableObject
{
    private string _label;

    public AotOptLevelOption(string value, string label)
    {
        Value = value;
        _label = label;
    }

    public string Value { get; }

    public string Label
    {
        get => _label;
        set => SetProperty(ref _label, value);
    }

    public override string ToString() => Label;
}