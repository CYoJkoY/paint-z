using PaintZ.PdnCompat;

namespace PaintZ.SamplePlugin;

public sealed class InvertEffect : IPaintZEffectWithProperties
{
    public string Id => "paintz.sample.invert";

    public IReadOnlyList<EffectProperty> DescribeProperties() => [new("Amount", "number", "1")];

    public RgbaSurface Render(RgbaSurface source, EffectContext context, CancellationToken cancellationToken)
    {
        var amount = context.Properties.TryGetValue("Amount", out var requested) ? requested : 1;
        if (amount is < 0 or > 1) throw new ArgumentOutOfRangeException(nameof(context), "Amount must be between 0 and 1.");
        var pixels = (byte[])source.Pixels.Clone();
        for (var index = 0; index < pixels.Length; index += 4)
        {
            cancellationToken.ThrowIfCancellationRequested();
            for (var channel = 0; channel < 3; channel++)
                pixels[index + channel] = (byte)Math.Round(pixels[index + channel] + (255 - 2 * pixels[index + channel]) * amount);
        }
        return new RgbaSurface(source.Width, source.Height, pixels);
    }
}
