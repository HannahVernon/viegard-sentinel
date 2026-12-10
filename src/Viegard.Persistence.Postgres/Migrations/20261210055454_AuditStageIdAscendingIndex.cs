using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Viegard.Persistence.Postgres.Migrations
{
    /// <inheritdoc />
    public partial class AuditStageIdAscendingIndex : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            // Rebuilds a multi-gigabyte index on audit_records during startup
            // migrations, so expect the admin start to pause for some minutes
            // and audit writes to wait while the build runs (same trade-off as
            // AddListFilterIndexes).  Ascending (stage, id) serves ORDER BY
            // stage, id in both directions and stage-filtered id DESC lists.
            migrationBuilder.DropIndex(
                name: "IX_audit_records_stage_id",
                table: "audit_records");

            migrationBuilder.CreateIndex(
                name: "IX_audit_records_stage_id",
                table: "audit_records",
                columns: new[] { "stage", "id" });
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropIndex(
                name: "IX_audit_records_stage_id",
                table: "audit_records");

            migrationBuilder.CreateIndex(
                name: "IX_audit_records_stage_id",
                table: "audit_records",
                columns: new[] { "stage", "id" },
                descending: new[] { false, true });
        }
    }
}
