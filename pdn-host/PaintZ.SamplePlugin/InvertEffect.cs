using PaintZ.PdnCompat;

namespace PaintZ.SamplePlugin;

public sealed class InvertEffect : IPaintZEffect
{
    public string Id => "paintz.sample.invert";

    public RgbaSurface Render(RgbaSurface source, EffectContext context, CancellationToken cancellationToken)
    {
        var pixels = (byte[])source.Pixels.Clone();
        for (var index = 0; index < pixels.Length; index += 4)
        {
            cancellationToken.ThrowIfCancellationRequested();
            pixels[index] = (byte)(255 - pixels[index]);
            pixels[index + 1] = (byte)(255 - pixels[index + 1]);
            pixels[index + 2] = (byte)(255 - pixels[index + 2]);
        }
        return new RgbaSurface(source.Width, source.Height, pixels);
    }
}
