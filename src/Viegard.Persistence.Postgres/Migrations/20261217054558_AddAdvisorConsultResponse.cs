using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Viegard.Persistence.Postgres.Migrations
{
    /// <inheritdoc />
    public partial class AddAdvisorConsultResponse : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "response_evidence_ids_json",
                table: "local_model_advisor_consults",
                type: "jsonb",
                nullable: true);

            migrationBuilder.AddColumn<string>(
                name: "response_json",
                table: "local_model_advisor_consults",
                type: "jsonb",
                nullable: true);

            migrationBuilder.AddColumn<string>(
                name: "response_reason",
                table: "local_model_advisor_consults",
                type: "text",
                nullable: true);

            migrationBuilder.AddColumn<string>(
                name: "response_verdict",
                table: "local_model_advisor_consults",
                type: "text",
                nullable: true);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropColumn(
                name: "response_evidence_ids_json",
                table: "local_model_advisor_consults");

            migrationBuilder.DropColumn(
                name: "response_json",
                table: "local_model_advisor_consults");

            migrationBuilder.DropColumn(
                name: "response_reason",
                table: "local_model_advisor_consults");

            migrationBuilder.DropColumn(
                name: "response_verdict",
                table: "local_model_advisor_consults");
        }
    }
}
