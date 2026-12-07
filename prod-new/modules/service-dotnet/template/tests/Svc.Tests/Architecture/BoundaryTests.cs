// verifies: units_ledger/zones_enforced
using Svc.Core;
using Svc.Orchestration;
using Svc.Shell;
using Svc.Tests.Support;

namespace Svc.Tests.Architecture;

public class BoundaryTests
{
    private static readonly string[] Ambient =
    [
        "Microsoft.AspNetCore", "Microsoft.Extensions", "OpenTelemetry", "System.Net", "System.IO", "System.Console",
    ];

    private static string[] Refs(Type t) => UnitFiles.ReferencedAssemblyNames(t);

    [Fact]
    public void Core_references_nothing_from_orchestration_shell_or_the_ambient_world()
    {
        var refs = Refs(typeof(LedgerRules));
        Assert.DoesNotContain(refs, static r => r.StartsWith("Svc.", StringComparison.Ordinal));
        Assert.DoesNotContain(refs, static r => Ambient.Any(p => r.StartsWith(p, StringComparison.Ordinal)));
    }

    [Fact]
    public void Orchestration_sees_core_only_and_never_the_shell_or_the_web()
    {
        var refs = Refs(typeof(LedgerService));
        Assert.Contains("Svc.Core", refs);
        Assert.DoesNotContain("Svc.Shell", refs);
        Assert.DoesNotContain(refs, static r => Ambient.Any(p => r.StartsWith(p, StringComparison.Ordinal)));
    }

    [Fact]
    public void The_shell_composes_every_zone()
    {
        var refs = Refs(typeof(ServiceHost));
        Assert.Contains("Svc.Core", refs);
        Assert.Contains("Svc.Orchestration", refs);
    }

    [Theory]
    [InlineData("Svc.Core", new string[0])]
    [InlineData("Svc.Orchestration", new[] { "Svc.Core" })]
    public void The_project_files_carry_the_same_boundary_the_compiler_enforces(string project, string[] allowed)
    {
        Assert.Equal(allowed, UnitFiles.ProjectReferenceNames(project));
        Assert.Equal(0, UnitFiles.PackageReferenceCount(project));
    }
}
