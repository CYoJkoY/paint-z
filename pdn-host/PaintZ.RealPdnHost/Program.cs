using System.Drawing;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;
using System.Runtime.Loader;
using System.Text.Json;
using System.Text.Json.Serialization;

const int maximumDimension = 32768;
const int maximumBytes = 512 * 1024 * 1024;
var jsonOptions = new JsonSerializerOptions(JsonSerializerDefaults.Web);

try
{
    if (args.Length != 2) throw new InvalidDataException("Usage: PaintZ.RealPdnHost <Paint.NET directory> <plugin DLL>");
    var request = await JsonSerializer.DeserializeAsync<Request>(Console.OpenStandardInput(), jsonOptions)
        ?? throw new InvalidDataException("Missing render request.");
    var paintNetDirectory = Path.GetFullPath(args[0]);
    var pluginPath = Path.GetFullPath(args[1]);
    if (!File.Exists(Path.Combine(paintNetDirectory, "PaintDotNet.Core.dll"))) throw new FileNotFoundException("Paint.NET API assemblies were not found.");
    if (!File.Exists(pluginPath)) throw new FileNotFoundException("Plugin assembly was not found.", pluginPath);

    AssemblyLoadContext.Default.Resolving += (_, name) =>
    {
        if (name.Name is null) return null;
        var candidate = Path.Combine(paintNetDirectory, $"{name.Name}.dll");
        if (!File.Exists(candidate)) return null;
        // Compile-time references load from the Paint.NET directory at runtime, so
        // return the already loaded instance and keep CLR type identity shared.
        return AssemblyLoadContext.Default.Assemblies.FirstOrDefault(assembly =>
            string.Equals(assembly.GetName().Name, name.Name, StringComparison.OrdinalIgnoreCase))
            ?? AssemblyLoadContext.Default.LoadFromAssemblyPath(candidate);
    };
    var coreAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Core");
    LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Effects");
    LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Effects.Legacy");
    var effectsCoreAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Effects.Core");
    var primitiveAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Primitives");
    var fileTypesAssembly = LoadPdnAssembly(paintNetDirectory, "PaintDotNet.FileTypes");
    // Validation of FileType requests resolves Paint.NET enums, so it must run
    // after the API assemblies are loaded into the default context.
    Validate(request);
    var pluginLoadContext = new PluginLoadContext(pluginPath, paintNetDirectory);
    try
    {
        var pluginAssembly = pluginLoadContext.LoadFromAssemblyPath(pluginPath);
        if (request.Action is "filetype-load" or "filetype-save" or "filetype-options")
        {
            request.SaveOptions?.CheckPlugin(pluginPath);
            var documentFactory = FileTypeBridge.GetDocumentFactory(fileTypesAssembly);
            var servicesContract = fileTypesAssembly.GetType("PaintDotNet.FileTypes.IFileTypeServiceProvider", throwOnError: true)!;
            var hostContract = fileTypesAssembly.GetType("PaintDotNet.FileTypes.IFileTypeHost", throwOnError: true)!;
            var host = CreateFileTypeProxy(hostContract, CreateFileTypeProxy(servicesContract, documentFactory));
            var response = FileTypeBridge.Execute(pluginAssembly, host, documentFactory, request, pluginPath);
            await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), response, response.GetType(), jsonOptions);
            return 0;
        }
        if (request.Action == "filetype-list")
        {
            var fileTypes = DescribeFileTypes(pluginAssembly, fileTypesAssembly);
            await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), new FileTypeListResponse(1, fileTypes), jsonOptions);
            return 0;
        }
        var classicEffect = effectsCoreAssembly.GetType("PaintDotNet.Effects.Effect", throwOnError: true)!;
        if (request.Action == "list")
        {
            var names = pluginAssembly.GetExportedTypes()
                .Where(type => IsClassicEffect(type, classicEffect))
                .Select(type => type.FullName!)
                .Order(StringComparer.Ordinal)
                .ToArray();
            await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), new { protocolVersion = 1, effects = names }, jsonOptions);
            return 0;
        }
        var effectType = pluginAssembly.GetType(request.TypeName, throwOnError: true)!;
        if (!IsClassicEffect(effectType, classicEffect) || effectType.Assembly != pluginAssembly)
            throw new InvalidDataException("Expected a public classic Paint.NET effect with a parameterless constructor.");
        var effect = Activator.CreateInstance(effectType)!;
        using var effectLifetime = effect as IDisposable;
        ConfigureEffectServices(effect, effectType, paintNetDirectory);
        if (request.Action == "describe")
        {
            var descriptors = DescribeProperties(effect, effectType);
            await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), new DescribeResponse(1, request.TypeName, descriptors), jsonOptions);
            return 0;
        }
        if (request.Action != "render") throw new InvalidDataException("Unsupported operation.");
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

        var token = CreateConfigToken(effect, effectType, effectsCoreAssembly, request.Properties);
        effectType.GetMethod("SetRenderInfo", BindingFlags.Instance | BindingFlags.Public)!.Invoke(effect, [token, destinationArgs, sourceArgs]);

        var render = effectType.GetMethods(BindingFlags.Instance | BindingFlags.Public).Single(method => method.Name == "Render" && method.GetParameters().Length == 6);
        var rois = new[] { new Rectangle(request.Roi.X, request.Roi.Y, request.Roi.Width, request.Roi.Height) };
        render.Invoke(effect, [token, destinationArgs, sourceArgs, rois, 0, rois.Length]);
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
    finally
    {
        pluginLoadContext.Unload();
    }
}
catch (Exception error)
{
    for (var current = error; current is not null; current = current.InnerException)
        Console.Error.WriteLine($"{current.GetType().Name}: {current.Message}");
    if (Environment.GetEnvironmentVariable("PAINTZ_DEBUG_STACK") == "1")
        for (var current = error; current is not null; current = current.InnerException)
            Console.Error.WriteLine(current.StackTrace);
    return 1;
}

static bool IsClassicEffect(Type type, Type classicEffect) =>
    type.IsVisible && !type.IsAbstract && !type.ContainsGenericParameters && type.FullName is { Length: > 0 and <= 256 }
    && type.IsSubclassOf(classicEffect) && type.GetConstructor(Type.EmptyTypes) is not null;

static FileTypeDescriptor[] DescribeFileTypes(Assembly pluginAssembly, Assembly fileTypesAssembly)
{
    var factoryContract = fileTypesAssembly.GetType("PaintDotNet.FileTypes.IFileTypeFactory", throwOnError: true)!;
    var hostContract = fileTypesAssembly.GetType("PaintDotNet.FileTypes.IFileTypeHost", throwOnError: true)!;
    var servicesContract = fileTypesAssembly.GetType("PaintDotNet.FileTypes.IFileTypeServiceProvider", throwOnError: true)!;
    var services = CreateFileTypeProxy(servicesContract, null);
    var host = CreateFileTypeProxy(hostContract, services);
    var descriptors = new List<FileTypeDescriptor>();

    foreach (var factoryType in pluginAssembly.GetExportedTypes()
                 .Where(type => type.IsClass && !type.IsAbstract && !type.ContainsGenericParameters &&
                     factoryContract.IsAssignableFrom(type) && type.GetConstructor(Type.EmptyTypes) is not null)
                 .OrderBy(type => type.FullName, StringComparer.Ordinal))
    {
        var factory = Activator.CreateInstance(factoryType)!;
        using var factoryLifetime = factory as IDisposable;
        var instances = factoryContract.GetMethod("CreateFileTypes")!.Invoke(factory, [host]) as System.Collections.IEnumerable
            ?? throw new InvalidDataException($"FileType factory returned no list: {factoryType.FullName}");
        foreach (var fileType in instances)
        {
            if (fileType is null) throw new InvalidDataException($"FileType factory returned a null entry: {factoryType.FullName}");
            using var lifetime = fileType as IDisposable;
            using var info = fileType.GetType().GetProperty("Info")!.GetValue(fileType) as IDisposable;
            var infoType = info!.GetType();
            var name = infoType.GetProperty("Name")?.GetValue(info) as string
                ?? throw new InvalidDataException($"FileType has no name: {factoryType.FullName}");
            descriptors.Add(new FileTypeDescriptor(
                factoryType.FullName!,
                name,
                ReadStringList(infoType.GetProperty("LoadExtensions", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)?.GetValue(info)),
                ReadStringList(infoType.GetProperty("SaveExtensions", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)?.GetValue(info))));
        }
    }

    return descriptors.ToArray();
}

static string[] ReadStringList(object? value)
{
    if (value is not System.Collections.IEnumerable values) return [];
    return values.Cast<object?>().Select(item => item as string ??
        throw new InvalidDataException("A FileType extension must be a string.")).ToArray();
}

static object CreateFileTypeProxy(Type contract, object? services)
{
    var assemblyName = new AssemblyName($"PaintZ.FileTypeProxy.{Guid.NewGuid():N}");
    var assembly = AssemblyBuilder.DefineDynamicAssembly(assemblyName, AssemblyBuilderAccess.RunAndCollect);
    var ignoreAccessChecks = typeof(IgnoresAccessChecksToAttribute).GetConstructor([typeof(string)])!;
    foreach (var interfaceType in contract.GetInterfaces().Append(contract).Distinct())
        assembly.SetCustomAttribute(new CustomAttributeBuilder(ignoreAccessChecks, [interfaceType.Assembly.GetName().Name!]));

    var module = assembly.DefineDynamicModule(assemblyName.Name!);
    var builder = module.DefineType($"PaintZ.Generated.{Guid.NewGuid():N}", TypeAttributes.Public | TypeAttributes.Sealed);
    builder.AddInterfaceImplementation(contract);
    var servicesField = builder.DefineField("services", typeof(object), FieldAttributes.Private | FieldAttributes.InitOnly);
    var constructor = builder.DefineConstructor(MethodAttributes.Public, CallingConventions.Standard, [typeof(object)]);
    var constructorIl = constructor.GetILGenerator();
    constructorIl.Emit(OpCodes.Ldarg_0);
    constructorIl.Emit(OpCodes.Call, typeof(object).GetConstructor(Type.EmptyTypes)!);
    constructorIl.Emit(OpCodes.Ldarg_0);
    constructorIl.Emit(OpCodes.Ldarg_1);
    constructorIl.Emit(OpCodes.Stfld, servicesField);
    constructorIl.Emit(OpCodes.Ret);

    var interfaces = contract.GetInterfaces().Append(contract).Distinct();
    var methods = interfaces.SelectMany(type => type.GetMethods(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic))
        .DistinctBy(method => (method.Module.ModuleVersionId, method.MetadataToken));
    foreach (var interfaceMethod in methods)
    {
        if (interfaceMethod.IsGenericMethodDefinition)
            throw new NotSupportedException($"Generic FileType host method is not supported: {interfaceMethod}");

        var parameters = interfaceMethod.GetParameters();
        var method = builder.DefineMethod(interfaceMethod.Name,
            MethodAttributes.Public | MethodAttributes.Virtual | MethodAttributes.Final | MethodAttributes.NewSlot | MethodAttributes.HideBySig |
            (interfaceMethod.IsSpecialName ? MethodAttributes.SpecialName : 0),
            interfaceMethod.CallingConvention, interfaceMethod.ReturnType, parameters.Select(parameter => parameter.ParameterType).ToArray());
        var il = method.GetILGenerator();
        if (interfaceMethod.Name == "get_Services")
        {
            il.Emit(OpCodes.Ldarg_0);
            il.Emit(OpCodes.Ldfld, servicesField);
            il.Emit(OpCodes.Castclass, interfaceMethod.ReturnType);
        }
        else if (interfaceMethod.Name == "GetService")
        {
            if (parameters.Length != 1 || parameters[0].ParameterType != typeof(Type) || interfaceMethod.ReturnType != typeof(object))
                throw new NotSupportedException($"Unsupported FileType service lookup: {interfaceMethod}.");
            il.Emit(OpCodes.Ldarg_1);
            il.Emit(OpCodes.Ldarg_0);
            il.Emit(OpCodes.Ldfld, servicesField);
            il.Emit(OpCodes.Callvirt, typeof(Type).GetMethod(nameof(Type.IsInstanceOfType), [typeof(object)])!);
            var missing = il.DefineLabel();
            il.Emit(OpCodes.Brfalse_S, missing);
            il.Emit(OpCodes.Ldarg_0);
            il.Emit(OpCodes.Ldfld, servicesField);
            il.Emit(OpCodes.Ret);
            il.MarkLabel(missing);
            il.Emit(OpCodes.Ldnull);
        }
        else if (interfaceMethod.Name != "InternalImplementationOnly" || interfaceMethod.ReturnType != typeof(void))
        {
            il.Emit(OpCodes.Ldstr, $"The discovery host does not provide {interfaceMethod.DeclaringType?.FullName}.{interfaceMethod.Name}.");
            il.Emit(OpCodes.Newobj, typeof(NotSupportedException).GetConstructor([typeof(string)])!);
            il.Emit(OpCodes.Throw);
        }
        il.Emit(OpCodes.Ret);
        builder.DefineMethodOverride(method, interfaceMethod);
    }

    return Activator.CreateInstance(builder.CreateType()!, services)!;
}

static void Validate(Request request)
{
    if (request.ProtocolVersion != 3) throw new InvalidDataException("Unsupported protocol version.");
    if (request.Action is "list" or "filetype-list") return;
    if (request.Action is "filetype-load" or "filetype-save" or "filetype-options")
    {
        FileTypeBridge.Validate(request);
        return;
    }
    if (string.IsNullOrWhiteSpace(request.TypeName) || request.TypeName.Length > 256) throw new InvalidDataException("Invalid effect type name.");
    if (request.Action is not ("render" or "describe")) throw new InvalidDataException("Unsupported operation.");
    if (request.Action == "describe") return;
    if (request.Width is < 1 or > maximumDimension || request.Height is < 1 or > maximumDimension) throw new InvalidDataException("Invalid image dimensions.");
    if (request.Roi.X < 0 || request.Roi.Y < 0 || request.Roi.Width < 1 || request.Roi.Height < 1 || request.Roi.X > request.Width - request.Roi.Width || request.Roi.Y > request.Height - request.Roi.Height) throw new InvalidDataException("Invalid region of interest.");
    if (request.Properties.Count > 128 || request.Properties.Any(property => property.Key.Length is < 1 or > 128 || property.Value.ValueKind is not (JsonValueKind.Number or JsonValueKind.String or JsonValueKind.True or JsonValueKind.False or JsonValueKind.Array))) throw new InvalidDataException("Invalid effect properties.");
    var expectedBytes = checked((long)request.Width * request.Height * 4);
    if (expectedBytes > maximumBytes || Convert.FromBase64String(request.Pixels).LongLength != expectedBytes) throw new InvalidDataException("Invalid RGBA buffer length.");
}

static bool IsDoubleVector(object property) => property.GetType().FullName == "PaintDotNet.PropertySystem.DoubleVectorProperty";

static double[] ReadAxes(object property, string prefix) =>
    [ReadNumericBound(property, prefix + "X") ?? throw new InvalidDataException("Missing horizontal vector component."),
     ReadNumericBound(property, prefix + "Y") ?? throw new InvalidDataException("Missing vertical vector component.")];

static void SetVector(object property, string name, JsonElement value)
{
    if (value.ValueKind != JsonValueKind.Array || value.GetArrayLength() != 2)
        throw new InvalidDataException($"Property '{name}' requires a two-number array.");
    var minima = ReadAxes(property, "MinValue");
    var maxima = ReadAxes(property, "MaxValue");
    var components = new double[2];
    for (var axis = 0; axis < components.Length; axis++)
    {
        if (value[axis].ValueKind != JsonValueKind.Number || !value[axis].TryGetDouble(out var number) ||
            !double.IsFinite(number) || number < minima[axis] || number > maxima[axis])
            throw new InvalidDataException($"Invalid component {axis} for '{name}'.");
        components[axis] = number;
    }
    property.GetType().GetProperty("ValueX")!.SetValue(property, components[0]);
    property.GetType().GetProperty("ValueY")!.SetValue(property, components[1]);
    if (!ReadAxes(property, "Value").SequenceEqual(components))
        throw new InvalidDataException($"The effect rejected the vector for '{name}'.");
}

static PropertyDescriptor[] DescribeProperties(object effect, Type effectType)
{
    var collection = CreatePropertyCollection(effect, effectType);
    if (collection is null) return [];
    var namesProperty = collection.GetType().GetProperty("PropertyNames", BindingFlags.Instance | BindingFlags.Public)
        ?? throw new InvalidDataException("The effect property collection does not expose property names.");
    if (namesProperty.GetValue(collection) is not System.Collections.IEnumerable names)
        throw new InvalidDataException("The effect property names are not enumerable.");

    var tryGetProperty = collection.GetType().GetMethods(BindingFlags.Instance | BindingFlags.Public)
        .Single(method => method.Name == "TryGetProperty" && method.GetParameters().Length == 2);
    var descriptors = new List<PropertyDescriptor>();
    foreach (var nameValue in names)
    {
        if (nameValue is not string name) throw new InvalidDataException("An effect property name is not a string.");
        var arguments = new object?[] { name, null };
        if (tryGetProperty.Invoke(collection, arguments) is not true || arguments[1] is null)
            throw new InvalidDataException($"Could not inspect effect property: {name}");
        var property = arguments[1]!;
        if (IsDoubleVector(property))
        {
            var defaults = ReadAxes(property, "Value");
            descriptors.Add(new PropertyDescriptor(name, "vector2", JsonSerializer.Serialize(defaults), [], null, null,
                defaults, ReadAxes(property, "MinValue"), ReadAxes(property, "MaxValue")));
            continue;
        }
        var valueProperty = property.GetType().GetProperties(BindingFlags.Instance | BindingFlags.Public)
            .Where(candidate => candidate.Name == "Value" && candidate.GetIndexParameters().Length == 0 && candidate.GetMethod is not null)
            .OrderByDescending(candidate => InheritanceDepth(candidate.DeclaringType))
            .FirstOrDefault() ?? throw new InvalidDataException($"Effect property has no readable value: {name}");
        var (valueType, choices) = PropertySchema(property, valueProperty);
        var value = valueProperty.GetValue(property);
        var kind = valueType.IsEnum ? "enum" : valueType == typeof(bool) ? "boolean"
            : IsNumeric(valueType) ? "number" : valueType == typeof(string) ? "string" : "unsupported";
        var minimumValue = kind == "number" ? ReadNumericBound(property, "MinValue") : null;
        var maximumValue = kind == "number" ? ReadNumericBound(property, "MaxValue") : null;
        descriptors.Add(new PropertyDescriptor(name, kind, value?.ToString() ?? string.Empty, choices, minimumValue, maximumValue));
    }
    return descriptors.ToArray();
}

static (Type Type, string[] Choices) PropertySchema(object property, PropertyInfo accessor)
{
    var type = accessor.PropertyType;
    if (type == typeof(object) && accessor.GetValue(property) is Enum current &&
        property.GetType().GetProperty("ValueChoices")?.GetValue(property) is object[] options &&
        options.Length > 0 && options.All(option => option?.GetType() == current.GetType()))
    {
        return (current.GetType(), options.Select(option => option.ToString()!).ToArray());
    }
    return (type, type.IsEnum ? Enum.GetNames(type) : []);
}

static object? CreatePropertyCollection(object effect, Type effectType)
{
    var createCollection = effectType.GetMethod("CreatePropertyCollection", BindingFlags.Instance | BindingFlags.Public, []);
    if (createCollection is null) return null;
    return createCollection.Invoke(effect, []) ?? throw new InvalidDataException("The effect returned no property collection.");
}

static bool IsNumeric(Type type) => Type.GetTypeCode(type) is
    TypeCode.Byte or TypeCode.SByte or TypeCode.Int16 or TypeCode.UInt16 or TypeCode.Int32 or TypeCode.UInt32 or
    TypeCode.Int64 or TypeCode.UInt64 or TypeCode.Single or TypeCode.Double or TypeCode.Decimal;

static object? CreateConfigToken(object effect, Type effectType, Assembly effectsCoreAssembly, Dictionary<string, JsonElement> values)
{
    var properties = CreatePropertyCollection(effect, effectType);
    if (properties is null)
    {
        if (values.Count != 0) throw new InvalidDataException("The effect does not expose configurable properties.");
        return null;
    }

    var collectionType = properties.GetType();
    var tryGetProperty = collectionType.GetMethods(BindingFlags.Instance | BindingFlags.Public)
        .Single(method => method.Name == "TryGetProperty" && method.GetParameters().Length == 2);
    var arguments = new object?[] { null, null };
    foreach (var (name, value) in values)
    {
        arguments[0] = name;
        arguments[1] = null;
        if (tryGetProperty.Invoke(properties, arguments) is not true || arguments[1] is null) throw new InvalidDataException($"Unknown effect property: {name}");
        var property = arguments[1]!;
        if (IsDoubleVector(property))
        {
            SetVector(property, name, value);
            continue;
        }
        var valueProperty = property.GetType().GetProperties(BindingFlags.Instance | BindingFlags.Public)
            .Where(candidate => candidate.Name == "Value" && candidate.GetIndexParameters().Length == 0 && candidate.SetMethod is not null)
            .OrderByDescending(candidate => InheritanceDepth(candidate.DeclaringType))
            .First();
        var (valueType, choices) = PropertySchema(property, valueProperty);
        var converted = ConvertPropertyValue(name, value, valueType);
        if (valueType.IsEnum && !choices.Contains(converted.ToString()!))
            throw new InvalidDataException($"Unavailable option for '{name}'.");
        if (!valueType.IsEnum && IsNumeric(valueType)) ValidateNumericRange(name, converted, property);
        valueProperty.SetValue(property, converted);
    }

    var tokenType = effectsCoreAssembly.GetType("PaintDotNet.Effects.PropertyBasedEffectConfigToken", throwOnError: true)!;
    var constructor = tokenType.GetConstructors(BindingFlags.Instance | BindingFlags.Public)
        .Single(candidate => candidate.GetParameters().Length == 1 && candidate.GetParameters()[0].ParameterType == collectionType);
    return constructor.Invoke([properties]);
}

static double? ReadNumericBound(object property, string name)
{
    var boundProperty = property.GetType().GetProperty(name, BindingFlags.Instance | BindingFlags.Public);
    if (boundProperty?.GetMethod is null) return null;
    var value = boundProperty.GetValue(property);
    if (value is null || !IsNumeric(value.GetType())) return null;
    var numeric = Convert.ToDouble(value, System.Globalization.CultureInfo.InvariantCulture);
    if (!double.IsFinite(numeric)) throw new InvalidDataException($"Property {name} must be finite.");
    return numeric;
}

static void ValidateNumericRange(string name, object value, object property)
{
    var numeric = Convert.ToDouble(value, System.Globalization.CultureInfo.InvariantCulture);
    var minimum = ReadNumericBound(property, "MinValue");
    var maximum = ReadNumericBound(property, "MaxValue");
    if ((minimum is not null && numeric < minimum.Value) || (maximum is not null && numeric > maximum.Value))
        throw new InvalidDataException($"Property '{name}' is outside its declared range.");
}

static object ConvertPropertyValue(string name, JsonElement value, Type valueType)
{
    if (valueType == typeof(bool))
    {
        return value.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            JsonValueKind.Number when value.TryGetDouble(out var flag) && flag is 0 or 1 => flag == 1,
            _ => throw new InvalidDataException($"Boolean property '{name}' accepts true, false, 0 or 1."),
        };
    }

    if (valueType == typeof(string))
    {
        if (value.ValueKind != JsonValueKind.String) throw new InvalidDataException($"String property '{name}' requires a string.");
        return value.GetString()!;
    }

    if (!IsNumeric(valueType) && !valueType.IsEnum)
        throw new InvalidDataException($"Property '{name}' has unsupported type {valueType.Name}.");

    if (valueType.IsEnum)
    {
        if (value.ValueKind == JsonValueKind.String)
        {
            var text = value.GetString()!;
            if (!Enum.IsDefined(valueType, text))
                throw new InvalidDataException($"Property '{name}' is not a defined {valueType.Name} member: {text}");
            return Enum.Parse(valueType, text);
        }
        if (value.ValueKind != JsonValueKind.Number) throw new InvalidDataException($"Enum property '{name}' requires a member name or an integer value.");
    }
    else if (value.ValueKind != JsonValueKind.Number)
    {
        throw new InvalidDataException($"Numeric property '{name}' requires a number.");
    }

    var numeric = value.GetDouble();
    if (!double.IsFinite(numeric)) throw new InvalidDataException($"Property '{name}' requires a finite value.");
    var targetType = valueType.IsEnum ? Enum.GetUnderlyingType(valueType) : valueType;
    if (IsInteger(targetType) && numeric != Math.Truncate(numeric))
        throw new InvalidDataException($"Integer property '{name}' requires a whole number.");

    object converted;
    try
    {
        converted = Convert.ChangeType(numeric, targetType, System.Globalization.CultureInfo.InvariantCulture);
    }
    catch (Exception error) when (error is OverflowException or InvalidCastException or FormatException)
    {
        throw new InvalidDataException($"Property '{name}' is outside the range of {valueType.Name}.", error);
    }

    if (converted is float single && !float.IsFinite(single))
        throw new InvalidDataException($"Property '{name}' is outside the finite range of Single.");

    if (!valueType.IsEnum) return converted;
    var enumValue = Enum.ToObject(valueType, converted);
    if (!Enum.IsDefined(valueType, enumValue)) throw new InvalidDataException($"Property '{name}' is not a defined {valueType.Name} value.");
    return enumValue;
}

static bool IsInteger(Type type) => Type.GetTypeCode(type) is
    TypeCode.Byte or TypeCode.SByte or TypeCode.Int16 or TypeCode.UInt16 or TypeCode.Int32 or TypeCode.UInt32 or
    TypeCode.Int64 or TypeCode.UInt64;

static Assembly LoadPdnAssembly(string paintNetDirectory, string name) =>
    AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.Combine(paintNetDirectory, $"{name}.dll"));

static int InheritanceDepth(Type? type)
{
    var depth = 0;
    for (; type is not null; type = type.BaseType) depth++;
    return depth;
}

static IEnumerable<Type> BaseTypes(Type type)
{
    for (var current = type; current is not null; current = current.BaseType) yield return current;
}

static void ConfigureEffectServices(object effect, Type effectType, string paintNetDirectory)
{
    var appAssembly = LoadPdnAssembly(paintNetDirectory, "paintdotnet");
    LoadPdnAssembly(paintNetDirectory, "PaintDotNet.Resources");
    var factoryType = appAssembly.GetType("PaintDotNet.AppModel.EnumLocalizerFactory", throwOnError: true)!;
    Func<Type, bool> allowedEnumType = _ => true;
    var enumLocalizerFactory = Activator.CreateInstance(factoryType, BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic, null, [allowedEnumType], null)!;
    var servicesField = BaseTypes(effectType)
        .SelectMany(type => type.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly))
        .Single(field => field.FieldType == typeof(IServiceProvider) && field.Name == "services");
    servicesField.SetValue(effect, new EffectServiceProvider(enumLocalizerFactory));
}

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
sealed record Request(int ProtocolVersion, string TypeName, int Width, int Height, Roi Roi, Dictionary<string, JsonElement> Properties, string Pixels, string Action = "render",
    string? FileTypeName = null, string? Data = null, FileTypeLayerData[]? Layers = null, [property: JsonPropertyName("saveOptions")] FileTypeSavePreset? SaveOptions = null);
sealed record Response(int ProtocolVersion, int Width, int Height, string Pixels);
sealed record PropertyDescriptor(string Name, string Kind, string DefaultValue, string[] Choices, double? MinimumValue, double? MaximumValue,
    double[]? VectorDefault = null, double[]? VectorMinimum = null, double[]? VectorMaximum = null);
sealed record DescribeResponse(int ProtocolVersion, string TypeName, PropertyDescriptor[] Properties);
sealed record FileTypeDescriptor(string FactoryTypeName, string Name, string[] LoadExtensions, string[] SaveExtensions);
sealed record FileTypeListResponse(int ProtocolVersion, FileTypeDescriptor[] FileTypes);

sealed class EffectServiceProvider(object enumLocalizerFactory) : IServiceProvider
{
    public object? GetService(Type serviceType) =>
        serviceType.IsInstanceOfType(enumLocalizerFactory) ? enumLocalizerFactory : null;
}
