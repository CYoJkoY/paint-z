using PaintDotNet;
using PaintDotNet.ComponentModel;
using PaintDotNet.FileTypes;
using PaintDotNet.Imaging;
using PaintDotNet.Rendering;
using System.Buffers.Binary;
using System.Runtime.InteropServices;
using FileType = PaintDotNet.FileTypes.FileType;
using FileTypeOptions = PaintDotNet.FileTypes.FileTypeOptions;
using IFileType = PaintDotNet.FileTypes.IFileType;
using IFileTypeFactory = PaintDotNet.FileTypes.IFileTypeFactory;
using IFileTypeHost = PaintDotNet.FileTypes.IFileTypeHost;
using IReadOnlyFileTypeDocument = PaintDotNet.FileTypes.IReadOnlyFileTypeDocument;

namespace PaintZ.FileTypeSample;

public sealed class PaintZFileTypeFactory : IFileTypeFactory
{
    public IFileType[] CreateFileTypes(IFileTypeHost host) => [new PaintZFileType(host)];
}

public sealed class PaintZFileType(IFileTypeHost host)
    : FileType(host, "PaintZ FileType Sample", FileTypeOptions.Create() with
    {
        LoadExtensions = [".pzsample"],
        SaveExtensions = [".pzsample"],
        SupportsSavingLayers = false,
        IsSavingConfigurable = true,
    })
{
    private const int MaximumDimension = 32768;
    private const long MaximumBytes = 512L * 1024 * 1024;
    private static ReadOnlySpan<byte> Header => "mine"u8;

    protected override IFileTypeLoader OnCreateLoader() => new Loader(this);

    protected override IFileTypeSaver OnCreateSaver() => new Saver(this);

    private sealed class Loader(PaintZFileType fileType) : FileTypeLoader(fileType)
    {
        protected override IFileTypeDocument OnLoad(IFileTypeLoadContext context)
        {
            Span<byte> header = stackalloc byte[4];
            context.Input.ReadExactly(header);
            if (!header.SequenceEqual(PaintZFileType.Header)) throw new FormatException("Not a .pzsample file.");
            var width = ReadInt32(context.Input);
            var height = ReadInt32(context.Input);
            if (width is < 1 or > MaximumDimension || height is < 1 or > MaximumDimension ||
                (long)width * height * 4 > MaximumBytes)
                throw new FormatException("Invalid .pzsample dimensions.");
            var format = default(PixelFormat);
            context.Input.ReadExactly(MemoryMarshal.AsBytes(MemoryMarshal.CreateSpan(ref format, 1)));
            if (format != PixelFormats.Bgra32) throw new FormatException("The .pzsample sample only stores BGRA32 pixels.");

            var document = context.Factory.CreateDocumentBgra32(width, height);
            try
            {
                var layer = document.CreateBitmapLayer();
                try
                {
                    using (var bitmap = layer.GetBitmap())
                    using (var bitmapLock = bitmap.Lock())
                    {
                        var region = bitmapLock.AsRegionPtr();
                        for (var y = 0; y < height; y++) context.Input.ReadExactly(MemoryMarshal.AsBytes(region.Rows[y].Span));
                    }
                    document.Layers.Add(layer);
                }
                catch
                {
                    layer.Dispose();
                    throw;
                }
                return document;
            }
            catch
            {
                document.Dispose();
                throw;
            }
        }
    }

    private sealed class Saver(PaintZFileType fileType) : FileTypeSaver(fileType)
    {
        protected override IFileTypeSaveOptions OnCreateDefaultSaveOptions() => new SaveOptions();

        protected override void OnSave(IFileTypeSaveContext context)
        {
            var document = context.Document;
            var options = (SaveOptions)context.Options;
            if (document.PixelFormat != PixelFormats.Bgra32) throw new FormatException("The .pzsample sample only stores BGRA32 pixels.");
            if (document.Layers.Count != 1) throw new FormatException("The .pzsample sample stores exactly one layer.");

            context.Output.Write(PaintZFileType.Header);
            Span<byte> size = stackalloc byte[8];
            BinaryPrimitives.WriteInt32LittleEndian(size, document.Size.Width);
            BinaryPrimitives.WriteInt32LittleEndian(size[4..], document.Size.Height);
            context.Output.Write(size);
            var format = document.PixelFormat;
            context.Output.Write(MemoryMarshal.AsBytes(MemoryMarshal.CreateSpan(ref format, 1)));

            using var typed = document.CreateRef<IReadOnlyFileTypeDocument<ColorBgra32>>();
            var layer = typed.Layers[0];
            using var bitmap = layer.GetBitmap();
            using var bitmapLock = bitmap.Lock();
            var region = bitmapLock.AsRegionPtr();
            for (var row = 0; row < document.Size.Height; row++)
            {
                var pixels = MemoryMarshal.AsBytes(region.Rows[row].Span).ToArray();
                for (var offset = 0; offset < pixels.Length; offset += 4)
                {
                    pixels[offset + 2] = (byte)Math.Min(255, pixels[offset + 2] + options.RedOffset);
                    if (options.AlphaMode == "opaque") pixels[offset + 3] = 255;
                }
                context.Output.Write(pixels);
            }
        }
    }

    private sealed class SaveOptions : FileTypeSaveOptions
    {
        public string AlphaMode { get; private set; } = "preserve";
        public int RedOffset { get; private set; }

        protected override FileTypeSaveOptions OnClone() => new SaveOptions { AlphaMode = AlphaMode, RedOffset = RedOffset };

        protected override void OnSerializeTo(IFileTypePropertyBag output)
        {
            output["AlphaMode"] = AlphaMode;
            output["RedOffset"] = RedOffset.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }

        protected override void OnDeserializeFrom(IReadOnlyFileTypePropertyBag input)
        {
            if (!input.TryGetValue("AlphaMode", out var alphaMode) || alphaMode is not ("preserve" or "opaque") ||
                !input.TryGetValue("RedOffset", out var redOffset) ||
                !int.TryParse(redOffset, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out var value) ||
                value is < 0 or > 255)
                throw new FormatException("Invalid sample save options.");
            AlphaMode = alphaMode;
            RedOffset = value;
        }
    }

    private static int ReadInt32(Stream input)
    {
        Span<byte> bytes = stackalloc byte[4];
        input.ReadExactly(bytes);
        return BinaryPrimitives.ReadInt32LittleEndian(bytes);
    }
}
