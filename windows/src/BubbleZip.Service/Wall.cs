using System.Buffers.Binary;
using System.ComponentModel;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace BubbleZip.Service;

/// <summary>
/// The wall: filters of the Windows Filtering Platform that let out only our own sing-box. They
/// belong to Windows, not to this process: they stay when sing-box, the service or the app dies,
/// and they are there again after a restart, before any program starts. The rules repeat the Mac's
/// (`KitPaths.killSwitchRules`). Windows Firewall keeps its own settings.
///
/// Allowed: the PC itself, the tunnel, the service's own copy of sing-box, the exact address and
/// port of your proxy and VPN servers (they know the real address anyway), the local network
/// (without the ports a router could answer names or pages on) and DHCP. Everything else is closed,
/// IPv4 and IPv6, in both directions, and so is what virtual machines send through this PC.
/// </summary>
static unsafe class Wall
{
    static readonly Guid Provider = new("0f6a1f6e-52a5-4d0a-9d0b-6b1d1c8e7a01");
    static readonly Guid SubLayer = new("0f6a1f6e-52a5-4d0a-9d0b-6b1d1c8e7a02");
    /// <summary>The wall of the old scripts (wall-wfp.ps1).</summary>
    static readonly Guid KitProvider = new("5f6a7b8c-9d0e-4f1a-8b2c-3d4e5f6a7b8c");
    static readonly Guid KitSubLayer = new("6a7b8c9d-0e1f-4a2b-9c3d-4e5f6a7b8c9d");

    // fwpmu.h. The build on GitHub compares every value with the Windows SDK (ServiceTests.WallNumbersMatchTheWindowsSdk).
    internal static readonly Dictionary<string, Guid> Known = new()
    {
        ["FWPM_LAYER_ALE_AUTH_CONNECT_V4"] = new("c38d57d1-05a7-4c33-904f-7fbceee60e82"),
        ["FWPM_LAYER_ALE_AUTH_CONNECT_V6"] = new("4a72393b-319f-44bc-84c3-ba54dcb3b6b4"),
        ["FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V4"] = new("e1cd9fe7-f4b5-4273-96c0-592e487b8650"),
        ["FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V6"] = new("a3b42c97-9f04-4672-b87e-cee9c483257f"),
        ["FWPM_LAYER_IPFORWARD_V4"] = new("a82acc24-4ee1-4ee1-b465-fd1d25cb10a4"),
        ["FWPM_LAYER_IPFORWARD_V6"] = new("7b964818-19c7-493a-b71f-832c3684d28c"),
        ["FWPM_CONDITION_IP_LOCAL_INTERFACE"] = new("4cd62a49-59c3-4969-b7f3-bda5d32890a4"),
        ["FWPM_CONDITION_IP_FORWARD_INTERFACE"] = new("1076b8a5-6323-4c5e-9810-e8d3fc9e6136"),
        ["FWPM_CONDITION_IP_REMOTE_ADDRESS"] = new("b235ae9a-1d64-49b8-a44c-5ff3d9095045"),
        ["FWPM_CONDITION_IP_DESTINATION_ADDRESS"] = new("2d79133b-b390-45c6-8699-acaceaafed33"),
        ["FWPM_CONDITION_IP_PROTOCOL"] = new("3971ef2b-623e-4f9a-8cb1-6e79b806b9a7"),
        ["FWPM_CONDITION_IP_LOCAL_PORT"] = new("0c1ba1af-5765-453f-af22-a8f791ac775b"),
        ["FWPM_CONDITION_IP_REMOTE_PORT"] = new("c35a604d-d22b-4e1a-91b4-68f674ee674b"),
        ["FWPM_CONDITION_ALE_APP_ID"] = new("d78e1e87-8644-4ea5-9437-d809ecefc971"),
        ["FWPM_CONDITION_FLAGS"] = new("632ce23b-5167-435c-86d7-e903684aa80c"),
    };

    static Guid Layer(string name) => Known["FWPM_LAYER_" + name];
    static Guid Field(string name) => Known["FWPM_CONDITION_" + name];

    static readonly string[] Connect = ["ALE_AUTH_CONNECT_V4", "ALE_AUTH_CONNECT_V6"];
    static readonly string[] Sockets = [.. Connect, "ALE_AUTH_RECV_ACCEPT_V4", "ALE_AUTH_RECV_ACCEPT_V6"];
    static readonly string[] Forward = ["IPFORWARD_V4", "IPFORWARD_V6"];

    static readonly string[] Private4 = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10"];
    static readonly string[] Private6 = ["fe80::/10", "fc00::/7"];
    static readonly string[] Local4 = [.. Private4, "169.254.0.0/16", "224.0.0.0/4", "255.255.255.255/32"];
    static readonly string[] Local6 = [.. Private6, "ff00::/8"];
    static readonly ushort[] RouterPorts = [53, 80, 443, 853, 5351, 1900];

    enum Life { Boot, Persistent, Session }

    const uint ActionBlock = 0x1001, ActionPermit = 0x1002;
    const uint AlreadyExists = 0x80320009;
    static readonly uint[] NotFound = [0x80320003 /* filter */, 0x80320005 /* provider */, 0x80320007 /* sublayer */, 0x80320008 /* object */];

    // MARK: what the service calls

    /// <summary>Puts the wall up, or replaces one of an earlier version, in one step: there is no moment without it.</summary>
    /// <param name="servers">Your proxy and VPN servers. On some PCs Windows does not count a connection of
    /// sing-box as its own (antivirus and network drivers carry it on themselves), and then only the address tells it.</param>
    public static void Raise(string singBoxPath, IEnumerable<(IPAddress Address, ushort Port)> servers)
    {
        using var e = new Engine();
        e.Transaction(() =>
        {
            e.DeleteFilters(Provider, except: TunnelKeys);
            e.AddBase();
            foreach (var layer in Connect)
            {
                e.Add("boot loopback", layer, 15, ActionPermit, Life.Boot, Loopback);
                // Without a condition it works too, but netsh leaves it out of its list, and then nobody can check it.
                e.Add("boot block", layer, 0, ActionBlock, Life.Boot, NotLoopback);
            }
            var app = AppId(singBoxPath);
            foreach (var layer in Sockets)
            {
                var v6 = layer.EndsWith("V6", StringComparison.Ordinal);
                e.Add("loopback", layer, 15, ActionPermit, Life.Persistent, Loopback);
                e.Add("sing-box", layer, 15, ActionPermit, Life.Persistent, app);
                e.Add("local network", layer, 13, ActionPermit, Life.Persistent, [.. (v6 ? Local6 : Local4).Select(n => Net("IP_REMOTE_ADDRESS", n))]);
                e.Add("dhcp", layer, 13, ActionPermit, Life.Persistent,
                    new("IP_PROTOCOL", 1, 17), new("IP_LOCAL_PORT", 2, v6 ? 546u : 68u), new("IP_REMOTE_PORT", 2, v6 ? 547u : 67u));
                e.Add("block", layer, 0, ActionBlock, Life.Persistent);
            }
            foreach (var (address, port) in servers.Distinct())
            {
                var v6 = address.AddressFamily == AddressFamily.InterNetworkV6;
                e.Add($"server {address} {port}", Connect[v6 ? 1 : 0], 15, ActionPermit, Life.Persistent,
                    Net("IP_REMOTE_ADDRESS", $"{address}/{(v6 ? 128 : 32)}"), new("IP_REMOTE_PORT", 2, port));
            }
            foreach (var layer in Connect)
                foreach (var protocol in new uint[] { 6, 17 })
                    e.Add($"router {protocol}", layer, 14, ActionBlock, Life.Persistent,
                    [
                        .. (layer.EndsWith("V6", StringComparison.Ordinal) ? Private6 : Private4).Select(n => Net("IP_REMOTE_ADDRESS", n)),
                        new("IP_PROTOCOL", 1, protocol),
                        .. RouterPorts.Select(p => new Condition("IP_REMOTE_PORT", 2, p)),
                    ]);
            foreach (var layer in Forward)
            {
                e.Add("forward local", layer, 13, ActionPermit, Life.Persistent,
                    [.. (layer.EndsWith("V6", StringComparison.Ordinal) ? Local6 : Local4).Select(n => Net("IP_DESTINATION_ADDRESS", n))]);
                e.Add("forward block", layer, 0, ActionBlock, Life.Persistent);
            }
        });
    }

    /// <summary>Lets programs into the tunnel. The adapter is new at every start of sing-box, so the
    /// permission is too; it does not outlive a restart of the PC.</summary>
    public static void OpenTunnel(ulong luid)
    {
        using var e = new Engine();
        e.Transaction(() =>
        {
            foreach (var key in TunnelKeys) e.Delete(key);
            foreach (var layer in Sockets) e.Add("tunnel", layer, 15, ActionPermit, Life.Session, new Condition("IP_LOCAL_INTERFACE", 4, luid));
            foreach (var layer in Forward) e.Add("tunnel", layer, 15, ActionPermit, Life.Session, new Condition("IP_FORWARD_INTERFACE", 4, luid));
        });
    }

    public static void CloseTunnel()
    {
        using var e = new Engine();
        foreach (var key in TunnelKeys) e.Delete(key);
    }

    /// <summary>Lets one DNS server answer while the service looks up the names of the servers.</summary>
    public static void OpenNames(IPAddress dns)
    {
        if (dns.AddressFamily != AddressFamily.InterNetwork) return;
        using var e = new Engine();
        e.Transaction(() =>
        {
            e.Delete(Key("names", Connect[0]));
            e.Add("names", Connect[0], 15, ActionPermit, Life.Session, Net("IP_REMOTE_ADDRESS", $"{dns}/32"), new("IP_REMOTE_PORT", 2, 53), new("IP_PROTOCOL", 1, 17));
        });
    }

    public static void CloseNames()
    {
        using var e = new Engine();
        e.Delete(Key("names", Connect[0]));
    }

    /// <summary>Takes the wall down. Nothing of it is left in Windows.</summary>
    public static void Remove()
    {
        using var e = new Engine();
        e.Transaction(() =>
        {
            foreach (var key in BootKeys) e.Delete(key);
            e.DeleteFilters(Provider);
            e.DeleteBase(SubLayer, Provider);
        });
    }

    /// <summary>The name of a filter, ours or somebody else's.</summary>
    public static string? NameOf(ulong id)
    {
        using var e = new Engine();
        return e.NameOf(id);
    }

    /// <summary>The wall of the old scripts: its filters carry their own provider.</summary>
    public static void RemoveKitWall()
    {
        using var e = new Engine();
        e.Transaction(() =>
        {
            e.DeleteFilters(KitProvider);
            e.DeleteBase(KitSubLayer, KitProvider);
        });
    }

    /// <summary>Read from Windows itself. Nothing is sent to the network to find out.</summary>
    public static bool Holds()
    {
        using var e = new Engine();
        return Sockets.All(l => e.Exists(Key("block", l))) && Connect.All(l => e.Exists(Key("sing-box", l)));
    }

    // MARK: filters

    /// <summary>Conditions on one field are alternatives, on different fields all must hold.
    /// Type is FWP_DATA_TYPE; Data is for values that do not fit into 8 bytes.</summary>
    readonly record struct Condition(string Field, uint Type, ulong Value, byte[]? Data = null, uint Match = 0);

    static readonly Condition Loopback = new("FLAGS", 3, 1, Match: 6 /* FWP_MATCH_FLAGS_ALL_SET */);
    static readonly Condition NotLoopback = new("FLAGS", 3, 1, Match: 8 /* FWP_MATCH_FLAGS_NONE_SET */);

    static Guid Key(string name, string layer) => new(MD5.HashData(Encoding.UTF8.GetBytes($"bubblezip-wall|{name}|{layer}")));
    static readonly Guid[] TunnelKeys = [.. Sockets.Concat(Forward).Select(l => Key("tunnel", l))];
    static readonly Guid[] BootKeys = [.. Connect.SelectMany(l => new[] { Key("boot loopback", l), Key("boot block", l) })];

    static Condition Net(string field, string cidr)
    {
        var net = IPNetwork.Parse(cidr);
        var address = net.BaseAddress.GetAddressBytes();
        if (net.BaseAddress.AddressFamily == AddressFamily.InterNetworkV6) return new(field, 0x101, 0, [.. address, (byte)net.PrefixLength]);
        var data = new byte[8]; // FWP_V4_ADDR_AND_MASK: two numbers in host order
        BinaryPrimitives.WriteUInt32LittleEndian(data, BinaryPrimitives.ReadUInt32BigEndian(address));
        BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(4), net.PrefixLength == 0 ? 0 : uint.MaxValue << (32 - net.PrefixLength));
        return new(field, 0x100, 0, data);
    }

    static Condition AppId(string path)
    {
        Check(FwpmGetAppIdFromFileName0(path, out var blob), "sing-box");
        try { return new("ALE_APP_ID", 12, 0, new ReadOnlySpan<byte>(blob->Data, (int)blob->Size).ToArray()); }
        finally { FwpmFreeMemory0((void**)&blob); }
    }

    static void Check(uint code, string what)
    {
        if (code != 0) throw new WallException(what, code);
    }

    sealed class Engine : IDisposable
    {
        readonly nint handle;

        public Engine() => Check(FwpmEngineOpen0(null, 10 /* RPC_C_AUTHN_WINNT */, 0, 0, out handle), "engine");
        public void Dispose() => FwpmEngineClose0(handle);

        public void Transaction(Action body)
        {
            Check(FwpmTransactionBegin0(handle, 0), "transaction");
            try { body(); }
            catch { FwpmTransactionAbort0(handle); throw; }
            Check(FwpmTransactionCommit0(handle), "commit");
        }

        public void AddBase()
        {
            fixed (char* name = "Bubble Zip")
            {
                var provider = new FWPM_PROVIDER0 { Key = Provider, Name = name, Flags = 1 /* persistent */ };
                var code = FwpmProviderAdd0(handle, &provider, 0);
                if (code != AlreadyExists) Check(code, "provider");
                var owner = Provider;
                var sub = new FWPM_SUBLAYER0 { Key = SubLayer, Name = name, Flags = 1, ProviderKey = &owner, Weight = 0xFFFF };
                code = FwpmSubLayerAdd0(handle, &sub, 0);
                if (code != AlreadyExists) Check(code, "sublayer");
            }
        }

        public void DeleteBase(Guid sub, Guid provider)
        {
            var code = FwpmSubLayerDeleteByKey0(handle, &sub);
            if (!NotFound.Contains(code)) Check(code, "sublayer");
            code = FwpmProviderDeleteByKey0(handle, &provider);
            if (!NotFound.Contains(code)) Check(code, "provider");
        }

        public void Delete(Guid key)
        {
            var code = FwpmFilterDeleteByKey0(handle, &key);
            if (!NotFound.Contains(code)) Check(code, "filter");
        }

        public bool Exists(Guid key)
        {
            FWPM_FILTER0* f;
            if (FwpmFilterGetByKey0(handle, &key, &f) != 0) return false;
            FwpmFreeMemory0((void**)&f);
            return true;
        }

        public string? NameOf(ulong id)
        {
            FWPM_FILTER0* f;
            if (FwpmFilterGetById0(handle, id, &f) != 0) return null;
            var name = new string(f->Name);
            FwpmFreeMemory0((void**)&f);
            return name;
        }

        /// <summary>Every filter of a provider, also those an earlier version of the app added.</summary>
        public void DeleteFilters(Guid provider, Guid[]? except = null)
        {
            var ids = new List<ulong>();
            Check(FwpmFilterCreateEnumHandle0(handle, 0, out var list), "list");
            try
            {
                while (true)
                {
                    FWPM_FILTER0** entries;
                    Check(FwpmFilterEnum0(handle, list, 256, &entries, out var count), "list");
                    for (var i = 0; i < count; i++)
                        if (entries[i]->ProviderKey != null && *entries[i]->ProviderKey == provider && except?.Contains(entries[i]->Key) != true)
                            ids.Add(entries[i]->Id);
                    FwpmFreeMemory0((void**)&entries);
                    if (count < 256) break;
                }
            }
            finally { FwpmFilterDestroyEnumHandle0(handle, list); }
            foreach (var id in ids) Check(FwpmFilterDeleteById0(handle, id), "filter");
            if (provider == Provider) foreach (var key in BootKeys) Delete(key); // not in the list
        }

        public void Add(string name, string layer, byte weight, uint action, Life life, params Condition[] conditions)
        {
            var memory = new List<nint>();
            nint Copy(ReadOnlySpan<byte> data)
            {
                var p = Marshal.AllocHGlobal(data.Length);
                data.CopyTo(new Span<byte>((void*)p, data.Length));
                memory.Add(p);
                return p;
            }
            try
            {
                var c = stackalloc FWPM_FILTER_CONDITION0[Math.Max(conditions.Length, 1)];
                for (var i = 0; i < conditions.Length; i++)
                {
                    var x = conditions[i];
                    c[i] = new() { Field = Field(x.Field), Match = x.Match, Value = new() { Type = x.Type } };
                    c[i].Value.Value = x.Type switch
                    {
                        4 => (ulong)Copy(BitConverter.GetBytes(x.Value)), // FWP_UINT64 is a pointer
                        12 => (ulong)Copy(MemoryMarshal.AsBytes<FWP_BYTE_BLOB>([new() { Size = (uint)x.Data!.Length, Data = (byte*)Copy(x.Data) }])),
                        0x100 or 0x101 => (ulong)Copy(x.Data),
                        _ => x.Value,
                    };
                }
                var owner = Provider;
                fixed (char* title = "Bubble Zip: " + name)
                {
                    var filter = new FWPM_FILTER0
                    {
                        Key = Key(name, layer), Name = title, Layer = Layer(layer), SubLayer = SubLayer,
                        ProviderKey = &owner,
                        Flags = life switch { Life.Boot => 2u, Life.Persistent => 1u, _ => 0u },
                        Weight = new() { Type = 1, Value = weight },
                        ConditionCount = (uint)conditions.Length, Conditions = conditions.Length == 0 ? null : c,
                        ActionType = action,
                    };
                    Check(FwpmFilterAdd0(handle, &filter, 0, null), $"{name}, {layer}");
                }
            }
            finally { memory.ForEach(Marshal.FreeHGlobal); }
        }
    }

    // MARK: fwpuclnt.dll. The layouts are the 64-bit ones; there is no 32-bit build.

    [StructLayout(LayoutKind.Sequential)] struct FWP_BYTE_BLOB { public uint Size; public byte* Data; }
    [StructLayout(LayoutKind.Sequential)] struct FWP_VALUE0 { public uint Type; public ulong Value; }
    [StructLayout(LayoutKind.Sequential)] struct FWPM_FILTER_CONDITION0 { public Guid Field; public uint Match; public FWP_VALUE0 Value; }

    [StructLayout(LayoutKind.Explicit, Size = 200)]
    struct FWPM_FILTER0
    {
        [FieldOffset(0)] public Guid Key;
        [FieldOffset(16)] public char* Name;
        [FieldOffset(32)] public uint Flags;
        [FieldOffset(40)] public Guid* ProviderKey;
        [FieldOffset(64)] public Guid Layer;
        [FieldOffset(80)] public Guid SubLayer;
        [FieldOffset(96)] public FWP_VALUE0 Weight;
        [FieldOffset(112)] public uint ConditionCount;
        [FieldOffset(120)] public FWPM_FILTER_CONDITION0* Conditions;
        [FieldOffset(128)] public uint ActionType;
        [FieldOffset(176)] public ulong Id;
    }

    [StructLayout(LayoutKind.Explicit, Size = 64)]
    struct FWPM_PROVIDER0 { [FieldOffset(0)] public Guid Key; [FieldOffset(16)] public char* Name; [FieldOffset(32)] public uint Flags; }

    [StructLayout(LayoutKind.Explicit, Size = 72)]
    struct FWPM_SUBLAYER0
    {
        [FieldOffset(0)] public Guid Key;
        [FieldOffset(16)] public char* Name;
        [FieldOffset(32)] public uint Flags;
        [FieldOffset(40)] public Guid* ProviderKey;
        [FieldOffset(64)] public ushort Weight;
    }

    const string Dll = "fwpuclnt.dll";
    [DllImport(Dll)] static extern uint FwpmEngineOpen0(char* server, uint service, nint identity, nint session, out nint engine);
    [DllImport(Dll)] static extern uint FwpmEngineClose0(nint engine);
    [DllImport(Dll)] static extern uint FwpmTransactionBegin0(nint engine, uint flags);
    [DllImport(Dll)] static extern uint FwpmTransactionCommit0(nint engine);
    [DllImport(Dll)] static extern uint FwpmTransactionAbort0(nint engine);
    [DllImport(Dll)] static extern uint FwpmProviderAdd0(nint engine, FWPM_PROVIDER0* provider, nint sd);
    [DllImport(Dll)] static extern uint FwpmProviderDeleteByKey0(nint engine, Guid* key);
    [DllImport(Dll)] static extern uint FwpmSubLayerAdd0(nint engine, FWPM_SUBLAYER0* sublayer, nint sd);
    [DllImport(Dll)] static extern uint FwpmSubLayerDeleteByKey0(nint engine, Guid* key);
    [DllImport(Dll)] static extern uint FwpmFilterAdd0(nint engine, FWPM_FILTER0* filter, nint sd, ulong* id);
    [DllImport(Dll)] static extern uint FwpmFilterDeleteById0(nint engine, ulong id);
    [DllImport(Dll)] static extern uint FwpmFilterDeleteByKey0(nint engine, Guid* key);
    [DllImport(Dll)] static extern uint FwpmFilterGetById0(nint engine, ulong id, FWPM_FILTER0** filter);
    [DllImport(Dll)] static extern uint FwpmFilterGetByKey0(nint engine, Guid* key, FWPM_FILTER0** filter);
    [DllImport(Dll)] static extern uint FwpmFilterCreateEnumHandle0(nint engine, nint template, out nint list);
    [DllImport(Dll)] static extern uint FwpmFilterEnum0(nint engine, nint list, uint wanted, FWPM_FILTER0*** entries, out uint count);
    [DllImport(Dll)] static extern uint FwpmFilterDestroyEnumHandle0(nint engine, nint list);
    [DllImport(Dll, CharSet = CharSet.Unicode)] static extern uint FwpmGetAppIdFromFileName0(string path, out FWP_BYTE_BLOB* id);
    [DllImport(Dll)] static extern void FwpmFreeMemory0(void** p);
}

sealed class WallException(string what, uint code) : Exception($"{what}: 0x{code:X8} {new Win32Exception((int)code).Message}");
