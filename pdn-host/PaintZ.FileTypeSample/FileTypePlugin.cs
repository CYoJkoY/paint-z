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
        protected override void OnSave(IFileTypeSaveContext context)
        {
            var document = context.Document;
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
            for (var y = 0; y < document.Size.Height; y++) context.Output.Write(MemoryMarshal.AsBytes(region.Rows[y].Span));
        }
    }

    private static int ReadInt32(Stream input)
    {
        Span<byte> bytes = stackalloc byte[4];
        input.ReadExactly(bytes);
        return BinaryPrimitives.ReadInt32LittleEndian(bytes);
    }
}
