using System;
using System.IO;
using System.Text;
using System.Threading;

public static class Program
{
    public static int Main(string[] args)
    {
        if (Array.IndexOf(args, "export") >= 0)
        {
            int outputIndex = Array.IndexOf(args, "-o");
            if (outputIndex < 0 || outputIndex + 1 >= args.Length) return 2;
            string json = "{\"id\":123,\"messages\":[" +
                "{\"id\":101,\"type\":\"message\",\"file\":\"photo-a.jpg\",\"text\":\"Album title\",\"raw\":{\"ID\":101,\"Message\":\"Album title\",\"GroupedID\":9001,\"Media\":{\"Photo\":{\"ID\":1,\"Sizes\":[{\"Size\":209715200}]}}}}," +
                "{\"id\":102,\"type\":\"message\",\"file\":\"archive.zip\",\"raw\":{\"ID\":102,\"Message\":\"\",\"GroupedID\":9001,\"Media\":{\"Document\":{\"MimeType\":\"application/zip\",\"Size\":314572800}}}}]}";
            File.WriteAllText(args[outputIndex + 1], json, new UTF8Encoding(false));
            Console.WriteLine("Mock inventory exported");
            return 0;
        }

        Console.WriteLine("Demo Source(123):101 -> ~ ...  10.0% [=.......] [20 MB in 1s; 20 MB/s]");
        Thread.Sleep(1800);
        Console.WriteLine("Demo Source(123):101 -> ~ ...  55.0% [====....] [110 MB in 3s; 36.7 MB/s]");
        Thread.Sleep(1800);
        Console.WriteLine("Demo Source(123):101 -> ~ ... done! [200 MB in 5s; 40 MB/s]");
        Thread.Sleep(1200);
        Console.WriteLine("Demo Source(123):102 -> ~ ...  35.0% [===.....] [105 MB in 2s; 52.5 MB/s]");
        Thread.Sleep(1800);
        Console.WriteLine("Demo Source(123):102 -> ~ ... done! [300 MB in 6s; 50 MB/s]");
        return 0;
    }
}
