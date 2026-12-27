// The smallest application for docker/dotnet/Dockerfile. GET /write writes to /data.
var app = WebApplication.CreateBuilder(args).Build();
app.MapGet("/health", () => "ok");
app.MapGet("/write", () => { File.WriteAllText("/data/file", "written"); return File.ReadAllText("/data/file"); });
app.Run();
