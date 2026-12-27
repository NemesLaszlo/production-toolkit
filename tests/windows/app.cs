// The application of Services.Tests.ps1 and Scripts.Tests.ps1: a web server that answers with its version, which it reads from
// the folder where it starts. Version 1.2.0 is broken.
using System; using System.IO; using System.Net; using System.Net.Sockets; using System.Text;
class App {
    static void Main() {
        string version = File.ReadAllText("version.txt").Trim();
        if (version == "1.2.0") Environment.Exit(3);
        var listener = new TcpListener(IPAddress.Loopback, int.Parse(Environment.GetEnvironmentVariable("PORT")));
        listener.Start();
        while (true) {
            using (var client = listener.AcceptTcpClient()) {
                var stream = client.GetStream();
                stream.Read(new byte[4096], 0, 4096);
                var answer = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\nContent-Length: " + version.Length + "\r\n\r\n" + version);
                stream.Write(answer, 0, answer.Length);
            }
        }
    }
}
