// verifies: units_ledger/zones_enforced
using System.Reflection;
using System.Xml.Linq;
using Svc.Core;
using Svc.Orchestration;
using Svc.Shell;

namespace Svc.Tests.Architecture;

public class BoundaryTests
{
    private static readonly string[] Ambient =
    [
        "Microsoft.AspNetCore", "Microsoft.Extensions", "OpenTelemetry", "System.Net", "System.IO", "System.Console",
    ];

    private static string[] Refs(Assembly a) => [.. a.GetReferencedAssemblies().Select(static r => r.Name ?? string.Empty)];

    private static string SrcDir()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Svc.slnx")))
        {
            dir = dir.Parent;
        }

        return Path.Combine(dir?.FullName ?? throw new InvalidOperationException("Svc.slnx not found above the test output"), "src");
    }

    [Fact]
    public void Core_references_nothing_from_orchestration_shell_or_the_ambient_world()
    {
        var refs = Refs(typeof(LedgerRules).Assembly);
        Assert.DoesNotContain(refs, static r => r.StartsWith("Svc.", StringComparison.Ordinal));
        Assert.DoesNotContain(refs, static r => Ambient.Any(p => r.StartsWith(p, StringComparison.Ordinal)));
    }

    [Fact]
    public void Orchestration_sees_core_only_and_never_the_shell_or_the_web()
    {
        var refs = Refs(typeof(LedgerService).Assembly);
        Assert.Contains("Svc.Core", refs);
        Assert.DoesNotContain("Svc.Shell", refs);
        Assert.DoesNotContain(refs, static r => Ambient.Any(p => r.StartsWith(p, StringComparison.Ordinal)));
    }

    [Fact]
    public void The_shell_composes_every_zone()
    {
        var refs = Refs(typeof(ServiceHost).Assembly);
        Assert.Contains("Svc.Core", refs);
        Assert.Contains("Svc.Orchestration", refs);
    }

    [Theory]
    [InlineData("Svc.Core", new string[0])]
    [InlineData("Svc.Orchestration", new[] { "Svc.Core" })]
    public void The_project_files_carry_the_same_boundary_the_compiler_enforces(string project, string[] allowed)
    {
        var doc = XDocument.Load(Path.Combine(SrcDir(), project, project + ".csproj"));
        var projectRefs = doc.Descendants("ProjectReference").Select(static e => Path.GetFileNameWithoutExtension((string?)e.Attribute("Include") ?? string.Empty)).ToArray();
        Assert.Equal(allowed, projectRefs);
        Assert.Empty(doc.Descendants("PackageReference"));
    }
}
