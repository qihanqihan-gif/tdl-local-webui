using System;
using System.IO;

// Regression mock: dumps the RAW command line to a fixed file next to itself.
// Used to assert args like --template "{{ ... }}" survive worker invocation
// without being re-split by PowerShell or cmd.
public static class Program
{
    public static int Main(string[] args)
    {
        try
        {
            string dumpPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "mock-argdump.txt");
            File.WriteAllText(dumpPath, Environment.CommandLine, new System.Text.UTF8Encoding(false));
            Console.WriteLine("Demo Source(123):101 -> D:\\mock\\101_video.mp4.tmp  50.0% [====....] [100 MB in 5s; 20 MB/s]");
            Console.WriteLine("Demo Source(123):101 -> D:\\mock\\101_video.mp4.tmp done! [200 MB in 6s; 33 MB/s]");
            return 0;
        }
        catch { return 2; }
    }
}
