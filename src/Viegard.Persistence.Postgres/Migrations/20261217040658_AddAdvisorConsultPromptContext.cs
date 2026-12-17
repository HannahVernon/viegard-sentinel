using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Viegard.Persistence.Postgres.Migrations
{
    /// <inheritdoc />
    public partial class AddAdvisorConsultPromptContext : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<double>(
                name: "prompt_max_confidence_delta",
                table: "local_model_advisor_consults",
                type: "double precision",
                nullable: true);

            migrationBuilder.AddColumn<int>(
                name: "prompt_max_severity_delta",
                table: "local_model_advisor_consults",
                type: "integer",
                nullable: true);

            migrationBuilder.AddColumn<string>(
                name: "prompt_template_version",
                table: "local_model_advisor_consults",
                type: "text",
                nullable: true);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropColumn(
                name: "prompt_max_confidence_delta",
                table: "local_model_advisor_consults");

            migrationBuilder.DropColumn(
                name: "prompt_max_severity_delta",
                table: "local_model_advisor_consults");

            migrationBuilder.DropColumn(
                name: "prompt_template_version",
                table: "local_model_advisor_consults");
        }
    }
}
