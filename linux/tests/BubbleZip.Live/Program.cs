using BubbleZip.Core;

// Stands in for the app in the live check (live.sh). `start` and `apply` take the proxy and the program that goes directly:
//   BubbleZip start 203.0.113.1 1080 curl [--check]      BubbleZip status | stop | repair | inspect | log | reset | raw <json>
try
{
    JsonValue answer;
    switch (args[0])
    {
        case "start" or "apply":
            var proxy = new ProxyConnection { Name = "Live", Host = args[1], Port = int.Parse(args[2]), IsEnabled = true };
            var data = new AppData { Proxies = [proxy], ActiveProxyId = proxy.Id };
            data.Routing.RuleSets.Add(new RuleSet { Name = "Live", Rules = [new Rule { Name = "direct", Kind = MatchKind.App, Values = [args[3]], Route = RouteTarget.Direct }] });
            var config = new KitExporter(data, new MemorySecretStore(), "live").BuildService(RoutingMode.Split, "/nowhere", false, _ => true);
            answer = await ServiceClient.Call(args[0], ("config", Convert.ToBase64String(config.Encoded())), ("rules", JsonValue.Obj()), ("check", args.Contains("--check")));
            break;
        case "evil": // a config that names a file must be refused
            var bad = new ServiceConfig(JsonValue.Parse("""{"log":{"output":"/etc/passwd"},"inbounds":[],"outbounds":[],"route":{}}"""), null);
            answer = await ServiceClient.Call("start", ("config", Convert.ToBase64String(bad.Encoded())));
            break;
        case "fix": answer = await ServiceClient.Call("fix", ("what", args[1]), ("name", args.ElementAtOrDefault(2)), ("port", int.TryParse(args.ElementAtOrDefault(2), out var p) ? p : null)); break;
        default: answer = await ServiceClient.Call(args[0]); break;
    }
    Console.WriteLine(answer.ToJson());
    return 0;
}
catch (CoreException e) { Console.WriteLine($"ERROR {e.Message} {ServiceClient.LastError}"); return 1; }
