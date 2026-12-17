using System.Net;
using System.Security.Cryptography.X509Certificates;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.Extensions.Options;
using Viegard.AdminApi;
using Viegard.AdminApi.Api;
using Viegard.AdminApi.Auth;
using Viegard.AdminApi.Components;
using Viegard.AdminApi.Configuration;
using Viegard.AdminApi.Decisions;
using Viegard.AdminApi.Errors;
using Viegard.AdminApi.Signatures;
using Viegard.Actions.MikroTik;
using Viegard.Application.Actions;
using Viegard.Application.Audit;
using Viegard.Application.Auth;
using Viegard.Application.Classifiers;
using Viegard.Application.Configuration;
using Viegard.Application.Detection;
using Viegard.Application.Policy;
using Viegard.Application.Queues;
using Viegard.Application.Retention;
using Viegard.Application.Secrets;
using Viegard.Application.Stores;
using Viegard.Application.Telemetry;
using Viegard.Domain.Incidents;
using Viegard.Inference.Ollama;
using Viegard.Persistence.InMemory;
using Viegard.Persistence.Postgres;

var builder = WebApplication.CreateBuilder(args);

var exposure = builder.Configuration.GetSection(AdminExposureOptions.SectionName).Get<AdminExposureOptions>() ?? new();
var exposureMode = exposure.Exposure.ToLowerInvariant();
X509Certificate2? directCertificate = null;
if (exposureMode == AdminExposureModes.Direct)
{
    if (string.IsNullOrWhiteSpace(exposure.Tls.CertificatePath)
        || string.IsNullOrWhiteSpace(exposure.Tls.KeyPath)
        || !File.Exists(exposure.Tls.CertificatePath)
        || !File.Exists(exposure.Tls.KeyPath))
    {
        throw new InvalidOperationException(
            "Viegard admin direct exposure requires readable Viegard:Admin:Tls:CertificatePath and KeyPath PEM files.");
    }

    directCertificate = X509Certificate2.CreateFromPemFile(exposure.Tls.CertificatePath, exposure.Tls.KeyPath);
}

if (exposureMode == AdminExposureModes.Proxy && exposure.Proxy.TrustedNetworks.Length == 0)
{
    throw new InvalidOperationException(
        "Viegard admin proxy exposure requires at least one Viegard:Admin:Proxy:TrustedNetworks entry.");
}

builder.WebHost.ConfigureKestrel(options =>
{
    options.Limits.MaxRequestBodySize = 1024 * 1024;
    options.Limits.MaxRequestHeaderCount = 64;
    options.Limits.KeepAliveTimeout = TimeSpan.FromSeconds(75);

    if (directCertificate is not null)
    {
        options.ListenAnyIP(exposure.Tls.Port, listen => listen.UseHttps(directCertificate));
    }
});

builder.Services
    .AddOptions<AdminExposureOptions>()
    .Bind(builder.Configuration.GetSection(AdminExposureOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<AdminExposureOptions>, AdminExposureOptionsValidator>();

builder.Services
    .AddOptions<AdminAllowedSourcesOptions>()
    .Bind(builder.Configuration.GetSection(AdminAllowedSourcesOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<AdminAllowedSourcesOptions>, AdminAllowedSourcesOptionsValidator>();
builder.Services.AddSingleton(sp =>
    new AdminAllowedSourceGate(sp.GetRequiredService<IOptions<AdminAllowedSourcesOptions>>().Value.AllowedSources));

builder.Services
    .AddOptions<AdminAuthOptions>()
    .Bind(builder.Configuration.GetSection(AdminAuthOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<AdminAuthOptions>, AdminAuthOptionsValidator>();

builder.Services
    .AddOptions<DetectionOptions>()
    .Bind(builder.Configuration.GetSection(DetectionOptions.SectionName))
    .Validate(o => o.MaxInputCharsToScan > 0, "Detection MaxInputCharsToScan must be positive.")
    .Validate(o => o.MaxEvidencePerRule > 0, "Detection MaxEvidencePerRule must be positive.")
    .ValidateOnStart();

builder.Services
    .AddOptions<PolicyOptions>()
    .Bind(builder.Configuration.GetSection(PolicyOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<PolicyOptions>, PolicyOptionsValidator>();
builder.Services
    .AddOptions<ClassifierOptions>()
    .Bind(builder.Configuration.GetSection(ClassifierOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<ClassifierOptions>, ClassifierOptionsValidator>();
builder.Services
    .AddOptions<Viegard.Application.Burst.BurstDetectionOptions>()
    .Bind(builder.Configuration.GetSection(Viegard.Application.Burst.BurstDetectionOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<Viegard.Application.Burst.BurstDetectionOptions>, Viegard.Application.Burst.BurstDetectionOptionsValidator>();
builder.Services
    .AddOptions<Viegard.Application.Coalescing.IncidentCoalescingOptions>()
    .Bind(builder.Configuration.GetSection(Viegard.Application.Coalescing.IncidentCoalescingOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<Viegard.Application.Coalescing.IncidentCoalescingOptions>, Viegard.Application.Coalescing.IncidentCoalescingOptionsValidator>();
builder.Services
    .AddOptions<SessionSecurityOptions>()
    .Bind(builder.Configuration.GetSection(SessionSecurityOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<SessionSecurityOptions>, SessionSecurityOptionsValidator>();
builder.Services
    .AddOptions<JetPackFeedOptions>()
    .Bind(builder.Configuration.GetSection(JetPackFeedOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<JetPackFeedOptions>, JetPackFeedOptionsValidator>();
builder.Services
    .AddOptions<Viegard.Application.Doh.DohBlocklistOptions>()
    .Bind(builder.Configuration.GetSection(Viegard.Application.Doh.DohBlocklistOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<Viegard.Application.Doh.DohBlocklistOptions>, Viegard.Application.Doh.DohBlocklistOptionsValidator>();
builder.Services
    .AddOptions<LocalModelAdvisorOptions>()
    .Bind(builder.Configuration.GetSection(LocalModelAdvisorOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<LocalModelAdvisorOptions>, LocalModelAdvisorOptionsValidator>();

builder.Services.AddHttpContextAccessor();
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddRazorComponents();
builder.Services.AddCascadingAuthenticationState();
builder.Services.AddDataProtection();
builder.Services.AddScoped<UserDisplay>();
builder.Services.AddSingleton<TotpService>();
builder.Services.AddSingleton<RecoveryCodeService>();
builder.Services.AddSingleton<AdminPasswordService>();
builder.Services.AddSingleton<PendingTwoFactorCookie>();
builder.Services.AddSingleton<TotpSetupCookie>();
builder.Services.AddSingleton<RecoveryCodesCookie>();
builder.Services.AddSingleton<NewAppPasswordCookie>();
builder.Services.AddSingleton<WebAuthnStateCookie>();
builder.Services.AddSingleton<WebAuthnConfigurationProvider>();
builder.Services.AddSingleton<IWebAuthnService, Fido2WebAuthnService>();
builder.Services.AddSingleton<AdminAuthAuditor>();
builder.Services.AddSingleton<AdminConfigAuditor>();
builder.Services.AddSingleton<SatelliteRoleCredentialCookie>();
builder.Services.AddScoped<AdminCookieAuthenticationEvents>();
builder.Services.AddSingleton<IRouterCredentialProtector, AesGcmRouterCredentialProtector>();
builder.Services.AddSingleton<ISecondFactorSecretProtector, AesGcmSecondFactorSecretProtector>();
builder.Services.AddSingleton<RouterCertificateFetcher>();
builder.Services.AddSingleton<RouterConnectivityTester>();
builder.Services.AddSingleton<DecisionTargetResolver>();
builder.Services.AddSingleton<ClassifierSettingsSource>();
builder.Services.AddSingleton<Viegard.Application.Burst.BurstDetectionSettingsSource>();
builder.Services.AddSingleton<Viegard.Application.Doh.DohBlocklistSettingsSource>();
builder.Services.AddSingleton<Viegard.Application.Coalescing.IncidentCoalescingSettingsSource>();
builder.Services.AddSingleton<SessionSecuritySettingsSource>();
builder.Services.AddSingleton<IPendingStepUpActionStore, InMemoryPendingStepUpActionStore>();
builder.Services.AddSingleton<PolicyThresholdSource>();
builder.Services.AddSingleton<LocalModelAdvisorSource>();
builder.Services.AddSingleton<LocalModelAdvisorCategoryBandSource>();
builder.Services.AddSingleton<LocalModelAdvisorInjectionPatternSource>();
builder.Services.AddSingleton<LocalModelAdvisorInjectionDetector>();
builder.Services.AddSingleton<LocalModelAdvisorPromptTemplateSource>();
builder.Services.AddSingleton<LocalModelAdvisorPromptReconstructor>();
builder.Services.AddSingleton<Viegard.Application.Inference.Validation.ClassificationOutputValidator>();
builder.Services.AddSingleton(new HttpClient());
builder.Services.AddViegardOllamaInference();

builder.Services
    .AddOptions<AdminWebAuthnOptions>()
    .Bind(builder.Configuration.GetSection(AdminWebAuthnOptions.SectionName))
    .ValidateOnStart();
builder.Services.AddSingleton<IValidateOptions<AdminWebAuthnOptions>, AdminWebAuthnOptionsValidator>();

builder.Services
    .AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(options =>
    {
        options.Cookie.Name = AdminCookieNames.Session;
        options.Cookie.HttpOnly = true;
        options.Cookie.SecurePolicy = CookieSecurePolicy.Always;
        options.Cookie.SameSite = SameSiteMode.Strict;
        options.Cookie.Path = "/";
        options.LoginPath = "/login";
        options.AccessDeniedPath = "/login";
        options.EventsType = typeof(AdminCookieAuthenticationEvents);
        options.SlidingExpiration = false;
    })
    .AddScheme<AuthenticationSchemeOptions, AppPasswordAuthenticationHandler>(AppPasswordDefaults.SchemeName, null);
builder.Services.AddAuthorization(options =>
{
    // Read-only API endpoints accept either an interactive cookie session or
    // a read-only app password.  Every other endpoint keeps the default
    // policy, which authenticates via the cookie scheme only, so tokens are
    // fail-closed outside the opted-in surface.
    options.AddPolicy(AppPasswordDefaults.ReadOnlyApiPolicy, policy => policy
        .AddAuthenticationSchemes(CookieAuthenticationDefaults.AuthenticationScheme, AppPasswordDefaults.SchemeName)
        .RequireAuthenticatedUser());
});

builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(_ =>
        RateLimitPartition.GetFixedWindowLimiter("admin-global", _ => new FixedWindowRateLimiterOptions
        {
            PermitLimit = 300,
            Window = TimeSpan.FromMinutes(1),
            QueueLimit = 0,
        }));
    options.AddPolicy("auth", context =>
        RateLimitPartition.GetFixedWindowLimiter(GetClientPartitionKey(context), _ => new FixedWindowRateLimiterOptions
        {
            PermitLimit = 10,
            Window = TimeSpan.FromMinutes(1),
            QueueLimit = 2,
            QueueProcessingOrder = QueueProcessingOrder.OldestFirst,
        }));
});

if (exposureMode == AdminExposureModes.Proxy)
{
    builder.Services.Configure<ForwardedHeadersOptions>(options =>
    {
        options.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
        options.KnownIPNetworks.Clear();
        options.KnownProxies.Clear();
        foreach (var trustedNetwork in exposure.Proxy.TrustedNetworks)
        {
            options.KnownIPNetworks.Add(AdminProxyNetworkParser.Parse(trustedNetwork));
        }
    });
}

var secretProviderKind = builder.Configuration["Viegard:Secrets:Provider"] ?? "configuration";
switch (secretProviderKind)
{
    case "file":
        var secretsDirectory = builder.Configuration["Viegard:Secrets:Directory"]
            ?? throw new InvalidOperationException(
                "Viegard:Secrets:Directory must be configured when Viegard:Secrets:Provider is 'file'.");
        builder.Services.AddSingleton<ISecretProvider>(new FileSecretProvider(secretsDirectory));
        break;
    case "configuration":
        builder.Services.AddSingleton<ISecretProvider>(sp => new ConfigurationSecretProvider(builder.Configuration));
        break;
    default:
        throw new InvalidOperationException(
            $"Unknown secret provider '{secretProviderKind}'.  Supported: file, configuration.");
}

var persistenceProvider = builder.Configuration["Viegard:Persistence:Provider"] ?? "inmemory";
switch (persistenceProvider)
{
    case "postgres":
        builder.Services.AddViegardPostgresPersistence(builder.Configuration);
        break;

    case "inmemory":
        builder.Services.AddSingleton<IRawObservationStore, InMemoryRawObservationStore>();
        builder.Services.AddSingleton<IEventStore, InMemoryEventStore>();
        builder.Services.AddSingleton<IIncidentStore, InMemoryIncidentStore>();
        builder.Services.AddSingleton<IClassificationStore, InMemoryClassificationStore>();
        builder.Services.AddSingleton<IDecisionStore>(sp =>
            new InMemoryDecisionStore(sp.GetRequiredService<IClassificationStore>() as InMemoryClassificationStore));
        builder.Services.AddSingleton<IActionStore, InMemoryActionStore>();
        builder.Services.AddSingleton<ICorrectionStore, InMemoryCorrectionStore>();
        builder.Services.AddSingleton<IAdminUserStore, InMemoryAdminUserStore>();
        builder.Services.AddSingleton<IAdminSessionStore, InMemoryAdminSessionStore>();
        builder.Services.AddSingleton<IAdminErrorStore, InMemoryAdminErrorStore>();
        builder.Services.AddSingleton<IAppPasswordStore, InMemoryAppPasswordStore>();
        builder.Services.AddSingleton<IAuditLedger, InMemoryAuditLedger>();
        builder.Services.AddSingleton<IActiveBanStore, InMemoryActiveBanStore>();
        builder.Services.AddSingleton<IQueueTelemetryStore, InMemoryQueueTelemetryStore>();
        builder.Services.AddSingleton<IInstanceRegistryStore, InMemoryInstanceRegistryStore>();
        builder.Services.AddSingleton<ISourceOffsetStore, InMemorySourceOffsetStore>();
        builder.Services.AddSingleton<ICustomSignatureStore, InMemoryCustomSignatureStore>();
        builder.Services.AddSingleton<IIngestionFilterStore, InMemoryIngestionFilterStore>();
        builder.Services.AddSingleton<IRetentionSettingsStore, InMemoryRetentionSettingsStore>();
        builder.Services.AddSingleton<IJetPackFeedSettingsStore, InMemoryJetPackFeedSettingsStore>();
        builder.Services.AddSingleton<IJetPackDesiredAddressStore, InMemoryJetPackDesiredAddressStore>();
        builder.Services.AddSingleton<ILocalModelAdvisorSettingsStore, InMemoryLocalModelAdvisorSettingsStore>();
        builder.Services.AddSingleton<ILocalModelAdvisorCategoryBandStore, InMemoryLocalModelAdvisorCategoryBandStore>();
        builder.Services.AddSingleton<ILocalModelAdvisorInjectionPatternStore, InMemoryLocalModelAdvisorInjectionPatternStore>();
        builder.Services.AddSingleton<ILocalModelAdvisorPromptTemplateStore, InMemoryLocalModelAdvisorPromptTemplateStore>();
        builder.Services.AddSingleton<ILocalModelAdvisorResponseCacheStore, InMemoryLocalModelAdvisorResponseCacheStore>();
        builder.Services.AddSingleton<ILocalModelAdvisorConsultStore, InMemoryLocalModelAdvisorConsultStore>();
        builder.Services.AddSingleton<IPolicyThresholdSettingsStore, InMemoryPolicyThresholdSettingsStore>();
        builder.Services.AddSingleton<IClassifierSettingsStore, InMemoryClassifierSettingsStore>();
        builder.Services.AddSingleton<Viegard.Application.Burst.IBurstDetectionSettingsStore, InMemoryBurstDetectionSettingsStore>();
        builder.Services.AddSingleton<Viegard.Application.Doh.IDohBlocklistSettingsStore, InMemoryDohBlocklistSettingsStore>();
        builder.Services.AddSingleton<Viegard.Application.Doh.IDohDesiredAddressStore, InMemoryDohDesiredAddressStore>();
        builder.Services.AddSingleton<Viegard.Application.Doh.IDohProbeResultStore, InMemoryDohProbeResultStore>();
        builder.Services.AddSingleton<Viegard.Application.Doh.IDohReconciliationProposalStore, InMemoryDohReconciliationProposalStore>();
        builder.Services.AddSingleton<Viegard.Application.Doh.IDohProbeSummaryStore, InMemoryDohProbeSummaryStore>();
        builder.Services.AddSingleton<Viegard.Application.Doh.IDohProbeTrigger, InMemoryDohProbeTrigger>();
        builder.Services.AddSingleton<Viegard.Application.Coalescing.IIncidentCoalescingSettingsStore, InMemoryIncidentCoalescingSettingsStore>();
        builder.Services.AddSingleton<ISessionSecuritySettingsStore, InMemorySessionSecuritySettingsStore>();
        builder.Services.AddSingleton<IPolicyPostureSettingsStore, InMemoryPolicyPostureSettingsStore>();
        builder.Services.AddSingleton<ISatelliteRoleStore, InMemorySatelliteRoleStore>();
        builder.Services.AddSingleton<IMikroTikRouterStore, InMemoryMikroTikRouterStore>();
        builder.Services.AddSingleton<IHostUpgradeCommandStore, InMemoryHostUpgradeCommandStore>();

        var eventsQueue = new ChannelWorkQueue<Guid>("events");
        var incidentsQueue = new ChannelWorkQueue<IncidentWorkItem>("incidents");
        var classificationsQueue = new ChannelWorkQueue<ClassificationWorkItem>("classifications");
        var actionsQueue = new ChannelWorkQueue<ActionWorkItem>("actions");
        builder.Services.AddSingleton<IWorkQueue<Guid>>(eventsQueue);
        builder.Services.AddSingleton<IQueueStatsSource>(eventsQueue);
        builder.Services.AddSingleton<IWorkQueue<IncidentWorkItem>>(incidentsQueue);
        builder.Services.AddSingleton<IQueueStatsSource>(incidentsQueue);
        builder.Services.AddSingleton<IWorkQueue<ClassificationWorkItem>>(classificationsQueue);
        builder.Services.AddSingleton<IQueueStatsSource>(classificationsQueue);
        builder.Services.AddSingleton<IWorkQueue<ActionWorkItem>>(actionsQueue);
        builder.Services.AddSingleton<IQueueStatsSource>(actionsQueue);
        break;

    default:
        throw new InvalidOperationException(
            $"Unknown persistence provider '{persistenceProvider}'.  Supported: inmemory, postgres.");
}

builder.Services.AddHostedService<AdminInstanceRegistrationService>();
builder.Services.AddHostedService<AdminLocalModelAdvisorRefreshWorker>();
builder.Services.AddHostedService<AdminSessionSecurityRefreshWorker>();
builder.Services.AddHostedService<Viegard.AdminApi.Configuration.RouterCredentialReprotectService>();

var app = builder.Build();

if (persistenceProvider == "postgres")
{
    await app.Services.MigrateViegardDatabaseAsync().ConfigureAwait(false);
}

await AdminBootstrapper.RunAsync(app.Services).ConfigureAwait(false);

if (exposureMode == AdminExposureModes.Proxy)
{
    app.UseForwardedHeaders();
}

app.Use(async (context, next) =>
{
    // WebAuthn uses a small first-party external script only; no inline
    // script or unsafe-inline allowance is needed.
    context.Response.Headers["Content-Security-Policy"] =
        "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; base-uri 'self'; form-action 'self'; frame-ancestors 'none'";
    context.Response.Headers["X-Content-Type-Options"] = "nosniff";
    context.Response.Headers["Referrer-Policy"] = "no-referrer";
    await next(context).ConfigureAwait(false);
});

app.Use(async (context, next) =>
{
    var gate = context.RequestServices.GetRequiredService<AdminAllowedSourceGate>();
    if (!gate.IsAllowed(context.Connection.RemoteIpAddress))
    {
        var logger = context.RequestServices.GetRequiredService<ILoggerFactory>().CreateLogger("Viegard.AdminApi.AllowedSources");
        logger.LogWarning(
            "Rejected admin request from non-allowed source {RemoteAddress}.",
            Viegard.Application.Logging.LogSanitizer.Sanitize(context.Connection.RemoteIpAddress?.ToString()));
        context.Response.StatusCode = StatusCodes.Status403Forbidden;
        return;
    }

    await next(context).ConfigureAwait(false);
});

if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Error", createScopeForErrors: true);
}

if (exposureMode != AdminExposureModes.Loopback)
{
    app.UseHsts();
    app.UseHttpsRedirection();
}
// Loopback mode assumes the operator does not publish this port beyond the
// local host.  Public or LAN exposure must use direct TLS or proxy mode.

app.UseStatusCodePagesWithReExecute("/not-found", createScopeForStatusCodePages: true);
app.UseRateLimiter();
app.UseAuthentication();
app.Use(async (context, next) =>
{
    var path = context.Request.Path;
    var authenticated = context.User.Identity?.IsAuthenticated == true;
    if (!authenticated
        && AppPasswordRequests.HasAppPasswordBearer(context)
        && AppPasswordRequests.EndpointAcceptsAppPasswords(context))
    {
        // UseAuthentication populated context.User from the default cookie
        // scheme only, so app-password bearers must authenticate here or
        // this gate cookie-challenges them before endpoint authorization
        // ever consults the scheme.  Only endpoints opted into the
        // read-only policy are considered, so a token principal never
        // widens the authenticated surface.
        var appPasswordResult = await context.AuthenticateAsync(AppPasswordDefaults.SchemeName).ConfigureAwait(false);
        if (appPasswordResult.Succeeded)
        {
            context.User = appPasswordResult.Principal;
            authenticated = true;
        }
        else
        {
            // An explicitly presented token that fails answers 401 rather
            // than a login-page redirect: honest API semantics.  The body
            // is written directly (with status-code pages disabled for
            // this response) because an empty 401 would be re-executed by
            // UseStatusCodePagesWithReExecute into /not-found, whose
            // cookie challenge turns the answer back into a login
            // redirect (found by external review of PR #97).
            var statusCodePages = context.Features.Get<Microsoft.AspNetCore.Diagnostics.IStatusCodePagesFeature>();
            if (statusCodePages is not null)
            {
                statusCodePages.Enabled = false;
            }

            context.Response.StatusCode = StatusCodes.Status401Unauthorized;
            context.Response.ContentType = "application/json";
            await context.Response.WriteAsync(
                """{"error":"App password was not accepted.  It may be malformed, revoked, or expired."}""",
                context.RequestAborted).ConfigureAwait(false);
            return;
        }
    }

    // Endpoint metadata is the source of truth for anonymous access: it
    // covers MapStaticAssets (whose asset URLs are fingerprinted in
    // Production, e.g. /app.<hash>.css) and [AllowAnonymous] components.
    // The path list remains for defense in depth on well-known routes.
    if (!authenticated && !IsAnonymousAllowedPath(path) && !EndpointAllowsAnonymous(context))
    {
        await context.ChallengeAsync(CookieAuthenticationDefaults.AuthenticationScheme).ConfigureAwait(false);
        return;
    }

    if (authenticated
        && !EndpointAllowsAnonymous(context)
        && !path.StartsWithSegments("/account")
        && !path.StartsWithSegments("/auth")
        && !path.StartsWithSegments("/login")
        && !path.StartsWithSegments("/healthz")
        && !path.StartsWithSegments("/_framework")
        && !path.StartsWithSegments("/js")
        && !path.StartsWithSegments("/app.css")
        && !path.StartsWithSegments("/Viegard.AdminApi.styles.css"))
    {
        var userIdClaim = context.User.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value;
        if (Guid.TryParse(userIdClaim, out var userId))
        {
            var users = context.RequestServices.GetRequiredService<IAdminUserStore>();
            var user = await users.GetByIdAsync(userId, context.RequestAborted).ConfigureAwait(false);
            if (user is { MustChangePassword: true } or { TotpEnrolled: false })
            {
                context.Response.Redirect("/account");
                return;
            }
        }
    }

    await next(context).ConfigureAwait(false);
});
app.UseAuthorization();
app.UseAntiforgery();

app.MapGet("/healthz", () => Results.Ok(new { status = "healthy", service = "viegard-admin" }))
    .AllowAnonymous();
app.MapGet("/status/queues", async (
    IQueueTelemetryStore telemetry,
    IInstanceRegistryStore registry,
    IRetentionSettingsStore retentionSettings,
    UserDisplay display,
    CancellationToken cancellationToken) =>
{
    await display.InitializeAsync().ConfigureAwait(false);
    var snapshots = await telemetry.GetLatestAsync(cancellationToken).ConfigureAwait(false);
    var registrations = await registry.ListAsync(cancellationToken).ConfigureAwait(false);
    var settings = await retentionSettings.GetAsync(cancellationToken).ConfigureAwait(false);
    var payload = QueueStatusPayload.Build(snapshots, registrations, DateTimeOffset.UtcNow, display.Format, settings);
    return Results.Json(payload);
}).RequireAuthorization(AppPasswordDefaults.ReadOnlyApiPolicy);
app.MapGet("/status/upgrades", async (
    IHostUpgradeCommandStore hostUpgrades,
    UserDisplay display,
    CancellationToken cancellationToken) =>
{
    var payload = await HostUpgradeStatusEndpoint
        .BuildPayloadAsync(hostUpgrades, display, cancellationToken)
        .ConfigureAwait(false);
    return Results.Json(payload);
}).RequireAuthorization(AppPasswordDefaults.ReadOnlyApiPolicy);
app.MapGet("/status/bans", async (
    IActiveBanStore activeBans,
    IActionStore actionStore,
    UserDisplay display,
    CancellationToken cancellationToken) =>
{
    await display.InitializeAsync().ConfigureAwait(false);
    var now = DateTimeOffset.UtcNow;
    var bans = await activeBans.ListUnexpiredAsync(now, cancellationToken).ConfigureAwait(false);
    var recent = await actionStore
        .ListRecentByProviderAsync(MikroTikBanActionProvider.MikroTikProviderId, 50, cancellationToken)
        .ConfigureAwait(false);
    return Results.Json(BanStatusPayload.Build(bans, recent, now, display.Format));
}).RequireAuthorization(AppPasswordDefaults.ReadOnlyApiPolicy);
app.MapAdminAuthEndpoints();
app.MapAdminAppPasswordEndpoints();
app.MapReadOnlyApiEndpoints();
app.MapAdminSignatureEndpoints();
app.MapAdminConfigurationEndpoints();
app.MapAdminDecisionEndpoints();
app.MapGet("/advisor/consults/{id:guid}/prompt", Viegard.AdminApi.Api.ReadOnlyApiEndpoints.GetAdvisorConsultPromptAsync)
    .RequireAuthorization();
app.MapAdminErrorEndpoints();
app.MapStaticAssets().AllowAnonymous();
app.MapRazorComponents<App>();

app.Run();

static string GetClientPartitionKey(HttpContext context) =>
    context.Connection.RemoteIpAddress is { } remote
        ? Viegard.Application.Auth.AdminIpBinding.Normalize(remote).ToString()
        : "unknown";

static bool EndpointAllowsAnonymous(HttpContext context) =>
    context.GetEndpoint()?.Metadata.GetMetadata<Microsoft.AspNetCore.Authorization.IAllowAnonymous>() is not null;

static bool IsAnonymousAllowedPath(PathString path) =>
    path.StartsWithSegments("/login")
    || path.StartsWithSegments("/healthz")
    || path.StartsWithSegments("/_framework")
    || path.StartsWithSegments("/_content")
    || path.StartsWithSegments("/js")
    || path.StartsWithSegments("/app.css")
    || path.StartsWithSegments("/Viegard.AdminApi.styles.css")
    || path.Equals("/auth/login", StringComparison.OrdinalIgnoreCase)
    || path.Equals("/auth/totp", StringComparison.OrdinalIgnoreCase)
    || path.Equals("/auth/webauthn/assert/options", StringComparison.OrdinalIgnoreCase)
    || path.Equals("/auth/webauthn/assert", StringComparison.OrdinalIgnoreCase);
