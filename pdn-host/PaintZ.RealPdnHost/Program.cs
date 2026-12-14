using System.Drawing;
using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;

const int maximumDimension = 32768;
const int maximumBytes = 512 * 1024 * 1024;
var jsonOptions = new JsonSerializerOptions(JsonSerializerDefaults.Web);

try
{
    if (args.Length != 2) throw new InvalidDataException("Usage: PaintZ.RealPdnHost <Paint.NET directory> <plugin DLL>");
    var request = await JsonSerializer.DeserializeAsync<Request>(Console.OpenStandardInput(), jsonOptions)
        ?? throw new InvalidDataException("Missing render request.");
    Validate(request);
    var paintNetDirectory = Path.GetFullPath(args[0]);
    var pluginPath = Path.GetFullPath(args[1]);
    if (!File.Exists(Path.Combine(paintNetDirectory, "PaintDotNet.Core.dll"))) throw new FileNotFoundException("Paint.NET API assemblies were not found.");
    if (!File.Exists(pluginPath)) throw new FileNotFoundException("Plugin assembly was not found.", pluginPath);

    AssemblyLoadContext.Default.Resolving += (_, name) =>
    {
        var candidate = Path.Combine(paintNetDirectory, $"{name.Name}.dll");
        return File.Exists(candidate) ? AssemblyLoadContext.Default.LoadFromAssemblyPath(candidate) : null;
    };

    var coreAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Core");
    LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Effects");
    LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Effects.Legacy");
    var effectsCoreAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Effects.Core");
    var primitiveAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Primitives");
    var pluginAssembly = AssemblyLoadContext.Default.LoadFromAssemblyPath(pluginPath);
    var effectType = pluginAssembly.GetType(request.TypeName, throwOnError: true)!;
    var effect = Activator.CreateInstance(effectType)!;
    var surfaceType = coreAssembly.GetType("PaintDotNet.Surface", throwOnError: true)!;
    var colorType = coreAssembly.GetType("PaintDotNet.ColorBgra", throwOnError: true)!;
    var renderArgsType = coreAssembly.GetType("PaintDotNet.RenderArgs", throwOnError: true)!;
    var sourceSurface = Activator.CreateInstance(surfaceType, request.Width, request.Height)!;
    var destinationSurface = Activator.CreateInstance(surfaceType, request.Width, request.Height)!;
    var sourcePixels = Convert.FromBase64String(request.Pixels);
    var colorIndexer = surfaceType.GetProperties().Single(property => property.Name == "Item" && property.GetIndexParameters().Length == 2 && property.GetIndexParameters().All(parameter => parameter.ParameterType == typeof(int)));
    for (var y = 0; y < request.Height; y++)
    for (var x = 0; x < request.Width; x++)
    {
        var offset = (y * request.Width + x) * 4;
        var color = Activator.CreateInstance(colorType)!;
        colorType.GetField("Bgra")!.SetValue(color, PackBgra(sourcePixels, offset));
        colorIndexer.SetValue(sourceSurface, color, [x, y]);
    }

    using var sourceArgs = (IDisposable)Activator.CreateInstance(renderArgsType, sourceSurface)!;
    using var destinationArgs = (IDisposable)Activator.CreateInstance(renderArgsType, destinationSurface)!;
    var environmentType = effectsCoreAssembly.GetType("PaintDotNet.Effects.EffectEnvironmentParameters", throwOnError: true)!;
    var environment = environmentType.GetProperty("DefaultParameters", BindingFlags.Static | BindingFlags.Public)!.GetValue(null)!;
    var selectionInfo = CreateSelectionInfo(effectsCoreAssembly, coreAssembly, primitiveAssembly, request.Roi);
    environmentType.GetField("selectionInfo", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(environment, selectionInfo);
    var environmentProperty = effectType.BaseType!.GetProperty("EnvironmentParameters", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)!;
    (environmentProperty.SetMethod ?? environmentProperty.GetSetMethod(nonPublic: true))!.Invoke(effect, [environment]);

    var render = effectType.GetMethods(BindingFlags.Instance | BindingFlags.Public).Single(method => method.Name == "Render" && method.GetParameters().Length == 6);
    var rois = new[] { new Rectangle(request.Roi.X, request.Roi.Y, request.Roi.Width, request.Roi.Height) };
    render.Invoke(effect, [null, destinationArgs, sourceArgs, rois, 0, rois.Length]);
    if (renderArgsType.GetProperty("Surface")?.GetValue(destinationArgs) is null)
        throw new InvalidDataException("The effect did not produce a destination surface.");

    var output = new byte[sourcePixels.Length];
    for (var y = 0; y < request.Height; y++)
    for (var x = 0; x < request.Width; x++)
    {
        var offset = (y * request.Width + x) * 4;
        var color = colorIndexer.GetValue(destinationSurface, [x, y])!;
        UnpackBgra((uint)colorType.GetField("Bgra")!.GetValue(color)!, output, offset);
    }

    await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), new Response(1, request.Width, request.Height, Convert.ToBase64String(output)), jsonOptions);
    return 0;
}
catch (Exception error)
{
    Console.Error.WriteLine($"{error.GetType().Name}: {error.Message}");
    return 1;
}

static void Validate(Request request)
{
    if (request.ProtocolVersion != 2) throw new InvalidDataException("Unsupported protocol version.");
    if (string.IsNullOrWhiteSpace(request.TypeName) || request.TypeName.Length > 256) throw new InvalidDataException("Invalid effect type name.");
    if (request.Width is < 1 or > maximumDimension || request.Height is < 1 or > maximumDimension) throw new InvalidDataException("Invalid image dimensions.");
    if (request.Roi.X < 0 || request.Roi.Y < 0 || request.Roi.Width < 1 || request.Roi.Height < 1 || request.Roi.X + request.Roi.Width > request.Width || request.Roi.Y + request.Roi.Height > request.Height) throw new InvalidDataException("Invalid region of interest.");
    var expectedBytes = checked((long)request.Width * request.Height * 4);
    if (expectedBytes > maximumBytes || Convert.FromBase64String(request.Pixels).LongLength != expectedBytes) throw new InvalidDataException("Invalid RGBA buffer length.");
}

static Assembly LoadPdnAssembly(string paintNetDirectory, string name) =>
    AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(paintNetDirectory, $"{name}.dll"));

static object CreateSelectionInfo(Assembly effectsCoreAssembly, Assembly coreAssembly, Assembly primitiveAssembly, Roi roi)
{
    var selectionInfoType = effectsCoreAssembly.GetType("PaintDotNet.Effects.EffectSelectionInfo", throwOnError: true)!;
    var selectionRegionType = coreAssembly.GetType("PaintDotNet.PdnRegion", throwOnError: true)!;
    var selectionRegion = Activator.CreateInstance(selectionRegionType, new Rectangle(roi.X, roi.Y, roi.Width, roi.Height))!;
    var rectType = primitiveAssembly.GetType("PaintDotNet.Rendering.RectInt32", throwOnError: true)!;
    var bounds = Activator.CreateInstance(rectType, roi.X, roi.Y, roi.Width, roi.Height)!;
    var constructor = selectionInfoType.GetConstructors(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)
        .Single(candidate => candidate.GetParameters().Length == 2 && candidate.GetParameters()[0].ParameterType == selectionRegionType);
    return constructor.Invoke([selectionRegion, bounds]);
}

static uint PackBgra(byte[] rgba, int offset) =>
    (uint)(rgba[offset + 2] | rgba[offset + 1] << 8 | rgba[offset] << 16 | rgba[offset + 3] << 24);

static void UnpackBgra(uint bgra, byte[] rgba, int offset)
{
    rgba[offset] = (byte)(bgra >> 16);
    rgba[offset + 1] = (byte)(bgra >> 8);
    rgba[offset + 2] = (byte)bgra;
    rgba[offset + 3] = (byte)(bgra >> 24);
}

sealed record Roi(int X, int Y, int Width, int Height);
sealed record Request(int ProtocolVersion, string TypeName, int Width, int Height, Roi Roi, string Pixels);
sealed record Response(int ProtocolVersion, int Width, int Height, string Pixels);
