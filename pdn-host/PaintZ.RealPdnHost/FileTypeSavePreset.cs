using PaintDotNet.FileTypes;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

sealed record FileTypeSavePreset(int ProtocolVersion, string TypeName, string FileTypeName, string PluginSha256,
    [property: JsonPropertyName("options")] Dictionary<string, string> Options)
{
    public const int MaximumBytes = 1024 * 1024;

    public void Validate(string typeName, string fileTypeName)
    {
        if (ProtocolVersion != 1 || TypeName != typeName || FileTypeName != fileTypeName ||
            PluginSha256 is not { Length: 64 } || !PluginSha256.All(char.IsAsciiHexDigit) ||
            Options.Count > 128)
            throw new InvalidDataException("Invalid FileType save preset identity or version.");
        ValidateBag(Options);
    }

    public static void ValidateBag(IEnumerable<KeyValuePair<string, string>> values)
    {
        var totalBytes = 0;
        var count = 0;
        foreach (var (name, value) in values)
        {
            if (++count > 128 || string.IsNullOrEmpty(name) || name.Length > 256 ||
                name.Contains('\0') || value is null || value.Length > 65536 || value.Contains('\0'))
                throw new InvalidDataException("Invalid FileType save option.");
            totalBytes = checked(totalBytes + Encoding.UTF8.GetByteCount(name) + Encoding.UTF8.GetByteCount(value));
            if (totalBytes > MaximumBytes / 2) throw new InvalidDataException("FileType save options exceed the size limit.");
        }
    }

    public static string HashPlugin(string pluginPath)
    {
        using var input = File.OpenRead(pluginPath);
        return Convert.ToHexStringLower(SHA256.HashData(input));
    }

    public void CheckPlugin(string pluginPath)
    {
        if (!string.Equals(PluginSha256, HashPlugin(pluginPath), StringComparison.Ordinal))
            throw new InvalidDataException("FileType save preset belongs to a different plugin build. Export a new preset.");
    }

    public static Dictionary<string, string> Serialize(IFileTypeDocumentFactory factory, IFileTypeSaveOptions options)
    {
        using var bag = factory.CreatePropertyBag().CreateRef<IFileTypePropertyBag>();
        options.SerializeTo(bag.Value);
        ValidateBag(bag.Value);
        return bag.Value.ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.Ordinal);
    }

    public static IFileTypeSaveOptions CreateOptions(IFileTypeSaver saver, IFileTypeDocumentFactory factory, FileTypeSavePreset? preset)
    {
        var options = saver.CreateDefaultSaveOptions()
            ?? throw new InvalidDataException("The FileType returned no default save options.");
        if (preset is null) return options;
        var defaults = Serialize(factory, options);
        if (preset.Options.Keys.Any(name => !defaults.ContainsKey(name)))
            throw new InvalidDataException("Unknown FileType save option.");
        using var bag = factory.CreatePropertyBag().CreateRef<IFileTypePropertyBag>();
        foreach (var (name, value) in defaults) bag.Value[name] = value;
        foreach (var (name, value) in preset.Options) bag.Value[name] = value;
        options.DeserializeFrom(bag.Value);
        var normalized = Serialize(factory, options);
        var expected = new Dictionary<string, string>(defaults, StringComparer.Ordinal);
        foreach (var (name, value) in preset.Options) expected[name] = value;
        if (!normalized.OrderBy(pair => pair.Key, StringComparer.Ordinal)
                .SequenceEqual(expected.OrderBy(pair => pair.Key, StringComparer.Ordinal)))
            throw new InvalidDataException("The FileType did not retain the requested save options. Use canonical serialized values.");
        return options;
    }
}
