using System.Reflection;
using System.Runtime.Loader;
using System.Text.Json;
using PaintZ.PdnCompat;

const int maximumDimension = 32768;
const int maximumBytes = 512 * 1024 * 1024;
var jsonOptions = new JsonSerializerOptions(JsonSerializerDefaults.Web);

try
{
    if (args.Length != 1) throw new InvalidDataException("Expected one plugin assembly path.");
    var request = await JsonSerializer.DeserializeAsync<Request>(Console.OpenStandardInput(), jsonOptions)
        ?? throw new InvalidDataException("Missing request.");
    Validate(request);
    var pluginPath = Path.GetFullPath(args[0]);
    var context = new PluginLoadContext(pluginPath);
    var assembly = context.LoadFromAssemblyPath(pluginPath);
    var pluginType = assembly.GetTypes().SingleOrDefault(type => !type.IsAbstract && typeof(IPaintZEffect).IsAssignableFrom(type))
        ?? throw new InvalidDataException("Plugin must contain exactly one concrete IPaintZEffect type.");
    var effect = (IPaintZEffect?)Activator.CreateInstance(pluginType)
        ?? throw new InvalidDataException("Could not create plugin effect.");
    if (!string.Equals(effect.Id, request.EffectId, StringComparison.Ordinal)) throw new InvalidDataException("Effect id mismatch.");
    if (request.Action == "describe")
    {
        var properties = effect is IPaintZEffectWithProperties described ? described.DescribeProperties() : [];
        await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), new DescribeResponse(1, effect.Id, properties), jsonOptions);
        return;
    }
    using var cancellation = new CancellationTokenSource();
    var source = new RgbaSurface(request.Width, request.Height, Convert.FromBase64String(request.Pixels));
    var result = effect.Render(source, new EffectContext(request.Width, request.Height, request.Properties), cancellation.Token);
    ValidateResult(request, result);
    await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), new Response(1, result.Width, result.Height, Convert.ToBase64String(result.Pixels)), jsonOptions);
}
catch (Exception error)
{
    Console.Error.WriteLine($"{error.GetType().Name}: {error.Message}");
    Environment.ExitCode = 1;
}

static void Validate(Request request)
{
    if (request.ProtocolVersion != 1) throw new InvalidDataException("Unsupported protocol version.");
    if (string.IsNullOrWhiteSpace(request.EffectId) || request.EffectId.Length > 128) throw new InvalidDataException("Invalid effect id.");
    if (request.Action is not ("render" or "describe")) throw new InvalidDataException("Unsupported action.");
    if (request.Action == "describe") return;
    if (request.Width is < 1 or > maximumDimension || request.Height is < 1 or > maximumDimension) throw new InvalidDataException("Invalid image dimensions.");
    var length = checked((long)request.Width * request.Height * 4);
    if (length > maximumBytes || Convert.FromBase64String(request.Pixels).LongLength != length) throw new InvalidDataException("Invalid RGBA buffer length.");
    if (request.Properties.Count > 128 || request.Properties.Any(property => property.Key.Length > 128 || !double.IsFinite(property.Value))) throw new InvalidDataException("Invalid effect properties.");
}

static void ValidateResult(Request request, RgbaSurface result)
{
    if (result.Width != request.Width || result.Height != request.Height || result.Pixels.Length != checked(request.Width * request.Height * 4))
        throw new InvalidDataException("Effect returned an invalid surface.");
}

sealed record Request(int ProtocolVersion, string EffectId, int Width, int Height, string Pixels, Dictionary<string, double> Properties, string Action = "render");
sealed record Response(int ProtocolVersion, int Width, int Height, string Pixels);
sealed record DescribeResponse(int ProtocolVersion, string EffectId, IReadOnlyList<EffectProperty> Properties);

sealed class PluginLoadContext(string pluginPath) : AssemblyLoadContext(isCollectible: true)
{
    private readonly AssemblyDependencyResolver resolver = new(pluginPath);

    protected override Assembly? Load(AssemblyName assemblyName)
    {
        if (assemblyName.Name == typeof(IPaintZEffect).Assembly.GetName().Name) return typeof(IPaintZEffect).Assembly;
        var path = resolver.ResolveAssemblyToPath(assemblyName);
        return path is null ? null : LoadFromAssemblyPath(path);
    }
}
