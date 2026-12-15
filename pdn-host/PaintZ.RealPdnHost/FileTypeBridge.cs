using PaintDotNet;
using PaintDotNet.ComponentModel;
using PaintDotNet.FileTypes;
using PaintDotNet.Imaging;
using PaintDotNet.Rendering;
using System.Reflection;
using System.Runtime.InteropServices;
using IFileType = PaintDotNet.FileTypes.IFileType;
using IFileTypeFactory = PaintDotNet.FileTypes.IFileTypeFactory;

static class FileTypeBridge
{
    private const int MaximumDimension = 32768;
    private const int MaximumBytes = 512 * 1024 * 1024;
    private const int MaximumLayers = 128;

    public static void Validate(Request request)
    {
        if (string.IsNullOrWhiteSpace(request.TypeName) || request.TypeName.Length > 256 ||
            string.IsNullOrWhiteSpace(request.FileTypeName) || request.FileTypeName.Length > 256)
            throw new InvalidDataException("A FileType factory type and FileType name are required.");

        if (request.Action == "filetype-options")
        {
            request.SaveOptions?.Validate(request.TypeName, request.FileTypeName);
            return;
        }

        if (request.Action == "filetype-load")
        {
            if (request.SaveOptions is not null) throw new InvalidDataException("Loading does not accept save options.");
            Decode(request.Data, null);
            return;
        }

        request.SaveOptions?.Validate(request.TypeName, request.FileTypeName);
        var bytesPerLayer = ValidateSize(request.Width, request.Height);
        if (request.Layers is not { Length: > 0 and <= MaximumLayers } layers ||
            (long)bytesPerLayer * layers.Length > MaximumBytes)
            throw new InvalidDataException("Invalid FileType layer count or total pixel size.");
        foreach (var layer in layers)
        {
            if (layer is null || layer.Name is null || layer.Name.Length > 256 ||
                !float.IsFinite(layer.Opacity) || layer.Opacity is < 0 or > 1)
                throw new InvalidDataException("Invalid FileType layer properties.");
            ParseBlendMode(layer.BlendMode);
            Decode(layer.Pixels, bytesPerLayer);
        }
    }

    public static object GetDocumentFactory(Assembly fileTypesAssembly)
    {
        var factoryImplementation = fileTypesAssembly.GetType("PaintDotNet.FileTypes.FileTypeDocumentFactory", throwOnError: true)!;
        return factoryImplementation.GetField("Instance", BindingFlags.Public | BindingFlags.Static)?.GetValue(null)
            ?? throw new NotSupportedException("This Paint.NET runtime does not expose the expected document factory.");
    }

    public static object Execute(Assembly pluginAssembly, object host, object sharedFactory, Request request, string pluginPath)
    {
        var factoryType = pluginAssembly.GetType(request.TypeName, throwOnError: true)!;
        if (!factoryType.IsVisible || factoryType.IsAbstract || factoryType.ContainsGenericParameters ||
            !typeof(IFileTypeFactory).IsAssignableFrom(factoryType) || factoryType.GetConstructor(Type.EmptyTypes) is null)
            throw new InvalidDataException("Expected a public FileType factory with a parameterless constructor.");

        var pluginFactory = (IFileTypeFactory)Activator.CreateInstance(factoryType)!;
        using var factoryLifetime = pluginFactory as IDisposable;
        var fileTypes = pluginFactory.CreateFileTypes((PaintDotNet.FileTypes.IFileTypeHost)host)
            ?? throw new InvalidDataException("The FileType factory returned no list.");
        try
        {
            IFileType? selected = null;
            foreach (var fileType in fileTypes)
            {
                if (fileType is null) throw new InvalidDataException("The FileType factory returned a null entry.");
                using var info = fileType.Info;
                if (!string.Equals(info.Name, request.FileTypeName, StringComparison.Ordinal)) continue;
                if (request.Action == "filetype-save" && request.Layers!.Length > 1 && !info.SupportsSavingLayers)
                    throw new NotSupportedException("This FileType cannot save multiple layers.");
                if (selected is not null) throw new InvalidDataException("The FileType name is ambiguous.");
                selected = fileType;
            }
            if (selected is null) throw new InvalidDataException("The requested FileType was not found.");

            using var documentFactory = ((IFileTypeDocumentFactory)sharedFactory).CreateRef<IFileTypeDocumentFactory>();
            if (request.Action == "filetype-options")
            {
                using var saver = selected.CreateSaver();
                var options = FileTypeSavePreset.CreateOptions(saver, documentFactory, request.SaveOptions);
                return new FileTypeSavePreset(1, request.TypeName, request.FileTypeName!,
                    FileTypeSavePreset.HashPlugin(pluginPath), FileTypeSavePreset.Serialize(documentFactory, options));
            }
            return request.Action == "filetype-load"
                ? Load(selected, request)
                : Save(selected, documentFactory, request);
        }
        finally
        {
            foreach (var fileType in fileTypes) fileType?.Dispose();
        }
    }

    private static FileTypeDocumentData Load(IFileType fileType, Request request)
    {
        using var input = new MemoryStream(Decode(request.Data, null), writable: false);
        using var loader = fileType.CreateLoader();
        using var document = loader.Load(input);
        var bytesPerLayer = ValidateSize(document.Size.Width, document.Size.Height);
        if (document.PixelFormat != PixelFormats.Bgra32)
            throw new NotSupportedException("The FileType bridge currently requires BGRA32 documents.");
        using var typed = document.CreateRef<IReadOnlyFileTypeDocument<ColorBgra32>>();
        if (typed.Layers.Count is < 1 or > MaximumLayers || (long)bytesPerLayer * typed.Layers.Count > MaximumBytes)
            throw new InvalidDataException("Invalid FileType layer count or total pixel size.");

        var layers = new FileTypeLayerData[typed.Layers.Count];
        for (var index = 0; index < layers.Length; index++)
        {
            var layer = typed.Layers[index];
            if (layer.Size != document.Size || layer.PixelFormat != PixelFormats.Bgra32)
                throw new NotSupportedException("FileType layers must match the BGRA32 document dimensions.");
            if (layer.Name is null || layer.Name.Length > 256 || !float.IsFinite(layer.Opacity) || layer.Opacity is < 0 or > 1 || !Enum.IsDefined(layer.BlendMode))
                throw new InvalidDataException("The FileType returned invalid layer properties.");
            using var bitmap = layer.GetBitmap();
            using var bitmapLock = bitmap.Lock();
            var region = bitmapLock.AsRegionPtr();
            var pixels = new byte[bytesPerLayer];
            for (var row = 0; row < document.Size.Height; row++)
                SwapRedBlue(MemoryMarshal.AsBytes(region.Rows[row].Span), pixels.AsSpan(row * document.Size.Width * 4, document.Size.Width * 4));
            layers[index] = new FileTypeLayerData(layer.Name, layer.Visible, layer.Opacity, layer.BlendMode.ToString(), Convert.ToBase64String(pixels));
        }
        return new FileTypeDocumentData(1, document.Size.Width, document.Size.Height, layers);
    }

    private static FileTypeBytesData Save(IFileType fileType, IFileTypeDocumentFactory factory, Request request)
    {
        using var document = factory.CreateDocumentBgra32(request.Width, request.Height);
        foreach (var data in request.Layers!)
        {
            var pixels = Decode(data.Pixels, checked(request.Width * request.Height * 4));
            var layer = document.CreateBitmapLayer();
            try
            {
                layer.Name = data.Name;
                layer.Visible = data.Visible;
                layer.Opacity = data.Opacity;
                layer.BlendMode = ParseBlendMode(data.BlendMode);
                using (var bitmap = layer.GetBitmap())
                using (var bitmapLock = bitmap.Lock())
                {
                    var region = bitmapLock.AsRegionPtr();
                    for (var row = 0; row < request.Height; row++)
                        SwapRedBlue(pixels.AsSpan(row * request.Width * 4, request.Width * 4), MemoryMarshal.AsBytes(region.Rows[row].Span));
                }
                document.Layers.Add(layer);
            }
            catch
            {
                layer.Dispose();
                throw;
            }
        }
        using var saver = fileType.CreateSaver();
        var options = FileTypeSavePreset.CreateOptions(saver, factory, request.SaveOptions);
        using var output = new LimitedFileTypeStream(MaximumBytes);
        saver.Save(output, document, options, null);
        if (output.Length == 0) throw new InvalidDataException("The FileType saver returned an empty file.");
        return new FileTypeBytesData(1, Convert.ToBase64String(output.ToArray()));
    }

    private static int ValidateSize(int width, int height)
    {
        if (width is < 1 or > MaximumDimension || height is < 1 or > MaximumDimension ||
            (long)width * height * 4 > MaximumBytes)
            throw new InvalidDataException("Invalid FileType document dimensions.");
        return checked(width * height * 4);
    }

    private static byte[] Decode(string? value, int? expectedLength)
    {
        if (string.IsNullOrEmpty(value) || value.Length > ((long)(expectedLength ?? MaximumBytes) + 2) / 3 * 4)
            throw new InvalidDataException("Invalid FileType buffer length.");
        var decoded = Convert.FromBase64String(value);
        if (decoded.Length == 0 || decoded.Length > MaximumBytes || (expectedLength is int expected && decoded.Length != expected))
            throw new InvalidDataException("Invalid FileType buffer length.");
        return decoded;
    }

    private static LayerBlendMode ParseBlendMode(string? name)
    {
        if (name is null || !Enum.GetNames<LayerBlendMode>().Contains(name, StringComparer.Ordinal))
            throw new InvalidDataException("Invalid FileType layer blend mode.");
        return Enum.Parse<LayerBlendMode>(name);
    }

    private static void SwapRedBlue(ReadOnlySpan<byte> source, Span<byte> destination)
    {
        if (source.Length != destination.Length || source.Length % 4 != 0)
            throw new InvalidDataException("Invalid FileType bitmap row length.");
        for (var offset = 0; offset < source.Length; offset += 4)
        {
            destination[offset] = source[offset + 2];
            destination[offset + 1] = source[offset + 1];
            destination[offset + 2] = source[offset];
            destination[offset + 3] = source[offset + 3];
        }
    }
}

sealed record FileTypeLayerData(string Name, bool Visible, float Opacity, string BlendMode, string Pixels);
sealed record FileTypeDocumentData(int ProtocolVersion, int Width, int Height, FileTypeLayerData[] Layers);
sealed record FileTypeBytesData(int ProtocolVersion, string Data);

sealed class LimitedFileTypeStream(int limit) : MemoryStream
{
    public override long Position
    {
        get => base.Position;
        set { CheckLength(value); base.Position = value; }
    }

    public override void SetLength(long value) { CheckLength(value); base.SetLength(value); }

    public override long Seek(long offset, SeekOrigin origin)
    {
        var target = checked((origin switch
        {
            SeekOrigin.Begin => 0,
            SeekOrigin.Current => Position,
            SeekOrigin.End => Length,
            _ => throw new ArgumentOutOfRangeException(nameof(origin)),
        }) + offset);
        CheckLength(target);
        return base.Seek(offset, origin);
    }

    public override void Write(byte[] buffer, int offset, int count) { CheckLength(checked(Position + count)); base.Write(buffer, offset, count); }
    public override void Write(ReadOnlySpan<byte> buffer) { CheckLength(checked(Position + buffer.Length)); base.Write(buffer); }
    public override void WriteByte(byte value) { CheckLength(checked(Position + 1)); base.WriteByte(value); }

    public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
    {
        CheckLength(checked(Position + count));
        return base.WriteAsync(buffer, offset, count, cancellationToken);
    }

    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
    {
        CheckLength(checked(Position + buffer.Length));
        return base.WriteAsync(buffer, cancellationToken);
    }

    private void CheckLength(long value)
    {
        if (value < 0 || value > limit) throw new InvalidDataException("The FileType output exceeds the byte limit.");
    }
}
