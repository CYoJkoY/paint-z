using System;
using System.Drawing;
using PaintDotNet;
using PaintDotNet.Effects;
using PaintZ.SampleChannels;

namespace PaintZ.ClassicSample;

public abstract class ChannelEffect : Effect
{
    protected ChannelEffect(string name) : base(name, (Image?)null, null, new EffectOptions()) { }

    protected abstract ColorBgra Transform(ColorBgra pixel);

    public override void Render(EffectConfigToken? token, RenderArgs destination, RenderArgs source,
        Rectangle[] regions, int startIndex, int length)
    {
        foreach (var region in regions.AsSpan(startIndex, length))
            RenderRegion(region, destination.Surface, source.Surface);
    }

    private void RenderRegion(Rectangle region, Surface destination, Surface source)
    {
        for (var row = region.Top; row < region.Bottom; row++)
        for (var column = region.Left; column < region.Right; column++)
            destination[column, row] = Transform(source[column, row]);
    }
}

public sealed class InvertRed : ChannelEffect
{
    public InvertRed() : base("Invert Red") { }
    protected override ColorBgra Transform(ColorBgra pixel) =>
        ColorBgra.FromBgra(pixel.B, pixel.G, Channels.Invert(pixel.R), pixel.A);
}

public sealed class SwapRedBlue : ChannelEffect
{
    public SwapRedBlue() : base("Swap Red and Blue") { }
    protected override ColorBgra Transform(ColorBgra pixel) =>
        ColorBgra.FromBgra(pixel.R, pixel.G, pixel.B, pixel.A);
}

public sealed class ConstructorProbe : ChannelEffect
{
    public ConstructorProbe() : base("Constructor probe") => throw new InvalidOperationException("Constructor invoked");
    protected override ColorBgra Transform(ColorBgra pixel) => pixel;
}

public sealed class Unrelated { }
