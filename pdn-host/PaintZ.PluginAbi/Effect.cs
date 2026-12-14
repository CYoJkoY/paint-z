namespace PaintZ.PdnCompat;

public sealed class EffectContext(int width, int height, IReadOnlyDictionary<string, double> properties)
{
    public int Width { get; } = width;
    public int Height { get; } = height;
    public IReadOnlyDictionary<string, double> Properties { get; } = properties;
}

public sealed class RgbaSurface(int width, int height, byte[] pixels)
{
    public int Width { get; } = width;
    public int Height { get; } = height;
    public byte[] Pixels { get; } = pixels;
}

public interface IPaintZEffect
{
    string Id { get; }
    RgbaSurface Render(RgbaSurface source, EffectContext context, CancellationToken cancellationToken);
}

public sealed record EffectProperty(string Name, string Kind, string DefaultValue);

public interface IPaintZEffectWithProperties : IPaintZEffect
{
    IReadOnlyList<EffectProperty> DescribeProperties();
}
