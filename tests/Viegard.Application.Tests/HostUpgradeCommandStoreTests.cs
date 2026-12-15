using Microsoft.Extensions.Time.Testing;
using Viegard.Application.Configuration;
using Viegard.Domain.Health;
using Viegard.Persistence.InMemory;

namespace Viegard.Application.Tests;

public sealed class HostUpgradeCommandStoreTests
{
    [Fact]
    public async Task In_memory_store_enforces_single_flight_and_cooldown()
    {
        var time = new FakeTimeProvider(new DateTimeOffset(2026, 9, 15, 17, 0, 0, TimeSpan.Zero));
        var store = new InMemoryHostUpgradeCommandStore(time);

        var requested = await store.RequestAsync("vm", "hannah");

        var pendingReject = await Assert.ThrowsAsync<HostUpgradeCommandRejectedException>(async () =>
            await store.RequestAsync("vm", "hannah"));
        Assert.Equal(HostUpgradeCommandRejectionReason.SingleFlight, pendingReject.Reason);

        var claimed = await store.ClaimNextPendingAsync("vm");
        Assert.NotNull(claimed);
        Assert.Equal(requested.Id, claimed.Id);
        Assert.Equal(HostUpgradeCommandStatus.Running, claimed.Status);
        Assert.NotNull(claimed.StartedAt);

        var runningReject = await Assert.ThrowsAsync<HostUpgradeCommandRejectedException>(async () =>
            await store.RequestAsync("vm", "hannah"));
        Assert.Equal(HostUpgradeCommandRejectionReason.SingleFlight, runningReject.Reason);

        var completed = await store.CompleteAsync(requested.Id, succeeded: true, detail: "already up to date");
        Assert.NotNull(completed);
        Assert.Equal(HostUpgradeCommandStatus.Succeeded, completed.Status);
        Assert.Equal("already up to date", completed.Detail);

        var cooldownReject = await Assert.ThrowsAsync<HostUpgradeCommandRejectedException>(async () =>
            await store.RequestAsync("vm", "hannah"));
        Assert.Equal(HostUpgradeCommandRejectionReason.Cooldown, cooldownReject.Reason);
        Assert.NotNull(cooldownReject.RetryAt);

        time.Advance(HostUpgradeCommandPolicy.Cooldown.Add(TimeSpan.FromSeconds(1)));
        var next = await store.RequestAsync("vm", "hannah");
        Assert.NotEqual(requested.Id, next.Id);
        Assert.Equal(HostUpgradeCommandStatus.Pending, next.Status);
    }

    [Fact]
    public async Task In_memory_store_supersedes_pending_commands_for_a_retired_target_only()
    {
        var time = new FakeTimeProvider(new DateTimeOffset(2026, 9, 16, 22, 0, 0, TimeSpan.Zero));
        var store = new InMemoryHostUpgradeCommandStore(time);

        var retired = await store.RequestAsync("sat-a", "hannah");
        var other = await store.RequestAsync("sat-b", "hannah");
        var running = await store.RequestAsync("sat-c", "hannah");
        Assert.NotNull(await store.ClaimNextPendingAsync("sat-c"));

        Assert.Equal(1, await store.SupersedePendingAsync("sat-a", "retired"));
        Assert.Equal(0, await store.SupersedePendingAsync("sat-c", "retired"));

        var commands = await store.ListRecentAsync();
        var supersededCommand = Assert.Single(commands, command => command.Id == retired.Id);
        Assert.Equal(HostUpgradeCommandStatus.Superseded, supersededCommand.Status);
        Assert.Equal("retired", supersededCommand.Detail);
        Assert.Equal(HostUpgradeCommandStatus.Pending, Assert.Single(commands, command => command.Id == other.Id).Status);
        Assert.Equal(HostUpgradeCommandStatus.Running, Assert.Single(commands, command => command.Id == running.Id).Status);

        // A superseded command neither blocks nor delays a later request,
        // so a satellite that is added again can be upgraded at once.
        Assert.Equal(HostUpgradeCommandStatus.Pending, (await store.RequestAsync("sat-a", "hannah")).Status);
    }

    [Fact]
    public async Task In_memory_store_cancels_only_a_pending_command_that_waited_long_enough()
    {
        var time = new FakeTimeProvider(new DateTimeOffset(2026, 12, 15, 12, 0, 0, TimeSpan.Zero));
        var store = new InMemoryHostUpgradeCommandStore(time);

        var waiting = await store.RequestAsync("sat-a", "hannah");
        var claimed = await store.RequestAsync("sat-b", "hannah");
        Assert.NotNull(await store.ClaimNextPendingAsync("sat-b"));

        time.Advance(HostUpgradeCommandPolicy.CancelablePendingAfter - TimeSpan.FromSeconds(1));
        Assert.Null(await store.CancelStalePendingAsync(waiting.Id, "hannah"));

        time.Advance(TimeSpan.FromSeconds(1));
        Assert.Null(await store.CancelStalePendingAsync(claimed.Id, "hannah"));
        Assert.Null(await store.CancelStalePendingAsync(Guid.NewGuid(), "hannah"));

        var cancelled = await store.CancelStalePendingAsync(waiting.Id, "hannah");
        Assert.NotNull(cancelled);
        Assert.Equal(HostUpgradeCommandStatus.Superseded, cancelled.Status);
        Assert.Null(cancelled.FinishedAt);
        Assert.Contains("hannah", cancelled.Detail, StringComparison.Ordinal);
        Assert.Null(await store.CancelStalePendingAsync(waiting.Id, "hannah"));

        // A cancelled command neither blocks nor delays the next request.
        Assert.Equal(HostUpgradeCommandStatus.Pending, (await store.RequestAsync("sat-a", "hannah")).Status);
    }

    [Fact]
    public void Pending_cancelable_helper_flags_only_pending_commands_past_the_cancel_age()
    {
        var requestedAt = new DateTimeOffset(2026, 12, 15, 12, 0, 0, TimeSpan.Zero);
        var pending = HostUpgradeCommandPolicy.NewRequest("vm", "hannah", requestedAt);
        var running = pending with { Status = HostUpgradeCommandStatus.Running };

        Assert.False(HostUpgradeCommandPolicy.IsPendingCancelable(pending, requestedAt.Add(HostUpgradeCommandPolicy.PendingStaleAfter)));
        Assert.False(HostUpgradeCommandPolicy.IsPendingCancelable(pending, requestedAt.Add(HostUpgradeCommandPolicy.CancelablePendingAfter).AddTicks(-1)));
        Assert.True(HostUpgradeCommandPolicy.IsPendingCancelable(pending, requestedAt.Add(HostUpgradeCommandPolicy.CancelablePendingAfter)));
        Assert.False(HostUpgradeCommandPolicy.IsPendingCancelable(running, requestedAt.AddHours(2)));
        Assert.Equal(20, HostUpgradeCommandPolicy.CancelablePendingAfterMinutes);
    }

    [Fact]
    public void Known_target_list_unions_registry_and_default_without_command_history()
    {
        var registrations = new[]
        {
            Registration("pipeline-1", upgradeTarget: null),
            Registration("satellite-a", upgradeTarget: "sat-a"),
            Registration("satellite-b", upgradeTarget: "sat-b"),
        };

        var targets = HostUpgradeTargetList.BuildKnownTargets(registrations);

        Assert.Equal(["vm", "sat-a", "sat-b"], targets);
    }

    [Fact]
    public void Pending_stale_helper_flags_only_old_pending_commands()
    {
        var requestedAt = new DateTimeOffset(2026, 9, 15, 17, 0, 0, TimeSpan.Zero);
        var oldEnough = HostUpgradeCommandPolicy.NewRequest("vm", "hannah", requestedAt);
        var recent = oldEnough with { RequestedAt = requestedAt.AddMinutes(2) };
        var running = oldEnough with { Status = HostUpgradeCommandStatus.Running };
        var now = requestedAt.Add(HostUpgradeCommandPolicy.PendingStaleAfter).AddSeconds(1);

        Assert.True(HostUpgradeCommandPolicy.IsPendingStale(oldEnough, now));
        Assert.False(HostUpgradeCommandPolicy.IsPendingStale(recent, now));
        Assert.False(HostUpgradeCommandPolicy.IsPendingStale(running, now));
    }

    private static InstanceRegistration Registration(string instanceId, string? upgradeTarget) => new()
    {
        InstanceId = instanceId,
        Version = "1.0.0",
        CommitSha = null,
        Roles = "sources",
        UpgradeTarget = upgradeTarget,
        HostName = "host.example.com",
        StartedAt = DateTimeOffset.UtcNow.AddHours(-1),
        ReportedAt = DateTimeOffset.UtcNow,
    };
}
