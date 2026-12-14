using System.Reflection;
using System.Runtime.Loader;

sealed class PluginLoadContext(string pluginPath, string paintNetDirectory) : AssemblyLoadContext(isCollectible: true)
{
    private static readonly HashSet<string> PlatformAssemblies =
        ((string?)AppContext.GetData("TRUSTED_PLATFORM_ASSEMBLIES") ?? string.Empty)
            .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Select(path => Path.GetFileNameWithoutExtension(path))
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

    private readonly AssemblyDependencyResolver resolver = new(pluginPath);
    private readonly string pluginDirectory = Path.GetDirectoryName(pluginPath)!;

    protected override Assembly? Load(AssemblyName assemblyName)
    {
        if (assemblyName.Name is null || PlatformAssemblies.Contains(assemblyName.Name)) return null;
        if (IsPaintNetAssemblyName(assemblyName.Name))
        {
            var shared = Default.Assemblies.FirstOrDefault(candidate =>
                string.Equals(candidate.GetName().Name, assemblyName.Name, StringComparison.OrdinalIgnoreCase));
            if (shared is not null) return shared;
            var pdnPath = Path.Combine(paintNetDirectory, $"{assemblyName.Name}.dll");
            return File.Exists(pdnPath) ? Default.LoadFromAssemblyPath(pdnPath) : null;
        }

        var path = resolver.ResolveAssemblyToPath(assemblyName);
        path ??= Path.Combine(pluginDirectory, $"{assemblyName.Name}.dll");
        return File.Exists(path) ? LoadFromAssemblyPath(path) : null;
    }

    protected override nint LoadUnmanagedDll(string unmanagedDllName)
    {
        var path = resolver.ResolveUnmanagedDllToPath(unmanagedDllName);
        return path is null ? nint.Zero : LoadUnmanagedDllFromPath(path);
    }

    internal static bool IsPaintNetAssemblyName(string name) =>
        name.StartsWith("PaintDotNet.", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(name, "paintdotnet", StringComparison.OrdinalIgnoreCase);
}
