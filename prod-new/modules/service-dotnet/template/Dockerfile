# Runtime image: the chiseled ASP.NET image (no shell, no package manager), pinned by digest in image.lock,
# running as the image's non-root numeric user. Framework-dependent publish: no trimming and no ReadyToRun
# (a trade documented in PRACTICES.md). Build with: make image
ARG SDK_IMAGE
ARG RUNTIME_IMAGE

FROM ${SDK_IMAGE} AS build
WORKDIR /src
COPY global.json nuget.config Directory.Build.props Directory.Packages.props BannedSymbols.txt .editorconfig ./
COPY src/Svc.Core/Svc.Core.csproj src/Svc.Core/packages.lock.json src/Svc.Core/
COPY src/Svc.Orchestration/Svc.Orchestration.csproj src/Svc.Orchestration/packages.lock.json src/Svc.Orchestration/
COPY src/Svc.Shell/Svc.Shell.csproj src/Svc.Shell/packages.lock.json src/Svc.Shell/
RUN dotnet restore src/Svc.Shell/Svc.Shell.csproj --locked-mode
COPY src ./src
RUN dotnet publish src/Svc.Shell/Svc.Shell.csproj -c Release --no-restore -o /out

FROM ${RUNTIME_IMAGE}
WORKDIR /app
COPY --from=build /out ./
USER 64198
ENV SVC_HOST=0.0.0.0 SVC_PORT=8080 DOTNET_EnableDiagnostics=0
EXPOSE 8080
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s CMD ["dotnet", "Svc.Shell.dll", "--healthcheck"]
ENTRYPOINT ["dotnet", "Svc.Shell.dll"]
