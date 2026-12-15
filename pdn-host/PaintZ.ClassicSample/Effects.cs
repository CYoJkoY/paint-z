using System;
using System.Drawing;
using PaintDotNet;
using PaintDotNet.Effects;
using PaintDotNet.PropertySystem;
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

public sealed class TypedPropertyProbe : PropertyBasedEffect
{
    public TypedPropertyProbe() : base("Typed property probe", (Image?)null, null, new EffectOptions()) { }

    protected override PropertyCollection OnCreatePropertyCollection() => new(
    [
        new Int32Property("Steps", 2, 0, 10),
        new BooleanProperty("Enabled", true),
        new StringProperty("Channel", "Tint"),
        StaticListChoiceProperty.CreateForEnum("Tint", EffectTint.Red),
    ]);

    protected override void OnRender(Rectangle[] regions, int startIndex, int length)
    {
        var steps = Token.GetProperty<Int32Property>("Steps").Value;
        var enabled = Token.GetProperty<BooleanProperty>("Enabled").Value;
        var channel = Token.GetProperty<StringProperty>("Channel").Value;
        var tint = (EffectTint)Token.GetProperty<StaticListChoiceProperty>("Tint").Value;
        var selectedTint = channel == "Tint" ? tint : Enum.Parse<EffectTint>(channel);
        foreach (var region in regions.AsSpan(startIndex, length))
        for (var row = region.Top; row < region.Bottom; row++)
        for (var column = region.Left; column < region.Right; column++)
        {
            var pixel = SrcArgs.Surface[column, row];
            DstArgs.Surface[column, row] = enabled
                ? ColorBgra.FromBgra(
                    (byte)Math.Min(255, pixel.B + (selectedTint == EffectTint.Blue ? steps : 0)),
                    (byte)Math.Min(255, pixel.G + (selectedTint == EffectTint.Green ? steps : 0)),
                    (byte)Math.Min(255, pixel.R + (selectedTint == EffectTint.Red ? steps : 0)),
                    pixel.A)
                : pixel;
        }
    }
}

public enum EffectTint { Red, Green = 5, Blue = 9 }

public sealed class VectorOffset : PropertyBasedEffect
{
    public VectorOffset() : base("Vector Offset", (Image?)null, null, new EffectOptions()) { }

    protected override PropertyCollection OnCreatePropertyCollection() => new(
    [
        new DoubleVectorProperty("Offset",
            new PaintDotNet.Rendering.Vector2Double(0, 0),
            new PaintDotNet.Rendering.Vector2Double(-1, -2),
            new PaintDotNet.Rendering.Vector2Double(1, 2)),
    ]);

    protected override void OnRender(Rectangle[] regions, int startIndex, int length)
    {
        var offset = Token.GetProperty<DoubleVectorProperty>("Offset");
        var horizontal = (int)Math.Round(offset.ValueX, MidpointRounding.AwayFromZero);
        var vertical = (int)Math.Round(offset.ValueY, MidpointRounding.AwayFromZero);
        var source = SrcArgs.Surface;
        foreach (var region in regions.AsSpan(startIndex, length))
        for (var row = region.Top; row < region.Bottom; row++)
        for (var column = region.Left; column < region.Right; column++)
            DstArgs.Surface[column, row] = source[Math.Clamp(column - horizontal, 0, source.Width - 1),
                Math.Clamp(row - vertical, 0, source.Height - 1)];
    }
}

public sealed class Unrelated { }
