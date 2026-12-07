// The ONE test file allowed to touch files, the process directory and reflection (tests/.editorconfig switches the test ban list off for
// exactly this path; the file is pinned by digest and mounted read-only). It exposes narrow, read-only functions, so a contributor test
// that needs them calls these and never names File, Directory, Assembly or a reflection type itself.
using System.Reflection;
using System.Text.RegularExpressions;
using System.Xml.Linq;

namespace Svc.Tests.Support;

public static partial class UnitFiles
{
    [GeneratedRegex(@"^[a-z][a-z-]*\.yaml$", RegexOptions.CultureInvariant, matchTimeoutMilliseconds: 1000)]
    private static partial Regex ObservabilityName();

    [GeneratedRegex(@"^Svc\.[A-Za-z]+$", RegexOptions.CultureInvariant, matchTimeoutMilliseconds: 1000)]
    private static partial Regex ProjectName();

    /// <summary>The text of one copied observability manifest (a plain lower-case yaml file name, nothing else).</summary>
    public static string ReadObservability(string file)
    {
        if (!ObservabilityName().IsMatch(file))
        {
            throw new ArgumentException("not an observability manifest name", nameof(file));
        }

        return File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "observability", file));
    }

    /// <summary>The simple names of the assemblies the assembly of <paramref name="type"/> references.</summary>
    public static string[] ReferencedAssemblyNames(Type type)
    {
        ArgumentNullException.ThrowIfNull(type);
        return [.. type.Assembly.GetReferencedAssemblies().Select(static r => r.Name ?? string.Empty)];
    }

    /// <summary>The ProjectReference names of one product project (Svc.Core, ...), read from its csproj.</summary>
    public static string[] ProjectReferenceNames(string project) =>
        [.. SourceProject(project).Descendants("ProjectReference").Select(static e => Path.GetFileNameWithoutExtension((string?)e.Attribute("Include") ?? string.Empty))];

    /// <summary>How many PackageReference items one product project declares.</summary>
    public static int PackageReferenceCount(string project) => SourceProject(project).Descendants("PackageReference").Count();

    private static XDocument SourceProject(string project)
    {
        if (!ProjectName().IsMatch(project))
        {
            throw new ArgumentException("not a product project name", nameof(project));
        }

        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Svc.slnx")))
        {
            dir = dir.Parent;
        }

        var src = Path.Combine(dir?.FullName ?? throw new InvalidOperationException("Svc.slnx not found above the test output"), "src");
        return XDocument.Load(Path.Combine(src, project, project + ".csproj"));
    }
}
