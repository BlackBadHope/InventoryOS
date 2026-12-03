import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:inventory_core/inventory_core.dart' hide DeviceIdentity;
import 'package:inventory_storage/inventory_storage.dart';
import 'package:inventory_sync/inventory_sync.dart';
import 'package:local_host/local_host.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final options = _CliOptions.parse(args);
  if (options.showHelp) {
    stdout.writeln(_CliOptions.usage);
    exit(0);
  }
  if (options.parseError != null) {
    stderr.writeln('Error: ${options.parseError}');
    stderr.writeln('');
    stderr.writeln(_CliOptions.usage);
    exit(64);
  }

  final dataDir = Directory(options.dataDir);
  await dataDir.create(recursive: true);

  final hostKeys = await _loadOrCreateHostKeys(
    File(p.join(dataDir.path, 'host_keys.json')),
  );
  final signer = HmacSha256Signer(
    keyId: hostKeys.signerKeyId,
    secret: hostKeys.signerSecret,
  );
  final clock = SystemClock();
  final ids = RandomIdGenerator();

  final dbPath = p.join(dataDir.path, 'inventory.db');
  final storage = await SqliteInventoryStorage.open(
    path: dbPath,
    verifier: signer,
    verifyOnOpen: true,
    strictActorMode: true,
  );

  // Bootstrap initial Owner role + admin user if database is brand new.
  String? bootstrappedOwnerId;
  if (await storage.latestRevision() == 0) {
    final bootstrapEngine = InventoryEngine(
      eventStore: storage.eventStore,
      signer: signer,
      clock: clock,
      ids: ids,
      securityMode: SecurityMode.bootstrap,
      localDeviceId: hostKeys.deviceId,
    );
    final bCtx = RequestContext(deviceId: hostKeys.deviceId);
    await bootstrapEngine.createRole(
      ctx: bCtx,
      name: 'Owner',
      permissions: Permissions.all,
      explicitId: 'role-owner',
    );
    final owner = await bootstrapEngine.createUser(
      ctx: bCtx,
      displayName: 'Host Owner',
      roleIds: const <String>['role-owner'],
      explicitId: 'user-owner',
    );
    bootstrappedOwnerId = owner.id;
  }

  final engine = InventoryEngine(
    eventStore: storage.eventStore,
    signer: signer,
    clock: clock,
    ids: ids,
    securityMode: SecurityMode.secured,
    localDeviceId: hostKeys.deviceId,
  );
  await engine.rebuildFromStore();

  final ownerUserId = bootstrappedOwnerId ??
      engine.state.users.values
          .where((u) => u.status == UserStatus.active)
          .map((u) => u.id)
          .firstOrNull ??
      'user-owner';

  final identity = await DeviceIdentity.fromSeed(
    deviceId: hostKeys.deviceId,
    seed32Bytes: hostKeys.identitySeed,
    displayName: options.hostName,
  );

  final peerRegistry = PairedPeerRegistry();
  final e2eeKeyRing = E2eeSpaceKeyRing();
  final pairingManager = PairingManager(
    localIdentity: identity,
    peerRegistry: peerRegistry,
    clock: clock,
  );
  final syncEngine = CausalSyncEngine(
    engine: engine,
    authProvider: peerRegistry,
    receiptStore: storage.receiptStore,
    deviceId: hostKeys.deviceId,
  );

  final interpreter = DeterministicSmartisInterpreter();
  final proposalStore = FileSmartisProposalStore(
    File(p.join(dataDir.path, 'smartis_proposals.json')),
  );
  final proposalLifecycle = SmartisProposalLifecycle(
    store: proposalStore,
    engine: engine,
    interpreter: interpreter,
  );

  final effectiveTier2Url = options.tier2LlmUrl ?? options.llmUrl;
  final llmClient = SmartisLlmClient(
    config: SmartisLlmConfig(
      baseUrl: effectiveTier2Url == null ? null : Uri.parse(effectiveTier2Url),
      modelName: options.llmModel,
    ),
    deterministicInterpreter: interpreter,
  );

  final supervisorConfig = SmartisSupervisorConfig(
    tier1LlmUrl:
        options.tier1LlmUrl == null ? null : Uri.parse(options.tier1LlmUrl!),
    tier2LlmUrl:
        effectiveTier2Url == null ? null : Uri.parse(effectiveTier2Url),
    tier2ModelName: options.llmModel,
    tier3CloudUrl: options.tier3CloudUrl == null
        ? null
        : Uri.parse(options.tier3CloudUrl!),
    tier3ApiKey: Platform.environment['SMARTIS_TIER3_API_KEY'],
    allowCloudEscalation: options.allowCloudEscalation,
    tier1MinConfidence: options.tier1MinConfidence,
    routerModelPath: options.routerModelPath,
  );
  final supervisor = SmartisSupervisor(
    config: supervisorConfig,
    deterministicInterpreter: interpreter,
    tier2Client: effectiveTier2Url == null ? null : llmClient,
  );

  final smartisService = SmartisHostService(
    engine: engine,
    proposalLifecycle: proposalLifecycle,
    interpreter: interpreter,
    llmClient: llmClient,
    supervisor: supervisor,
  );

  final bindAddress = _resolveBindAddress(options.host);
  final advertiseHost = options.advertiseHost ??
      (bindAddress == InternetAddress.anyIPv4
          ? await _detectLanIpv4()
          : bindAddress.address);

  final server = SmartisHostServer(
    syncEngine: syncEngine,
    peerRegistry: peerRegistry,
    pairingManager: pairingManager,
    smartisService: smartisService,
    e2eeKeyRing: e2eeKeyRing,
    hostName: options.hostName,
    advertiseHost: advertiseHost,
  );

  final uri = await server.start(
    bindAddress: bindAddress,
    bindPort: options.port,
  );

  stdout.writeln('InventoryOS SMARTIS Local Host started.');
  stdout.writeln('  Listen:    http://${bindAddress.address}:${server.port}');
  stdout.writeln('  Advertise: $uri');
  stdout.writeln('  Device ID: ${hostKeys.deviceId}');
  stdout.writeln('  Data Dir:  ${dataDir.absolute.path}');
  stdout.writeln('  LLM Mode:  ${smartisService.llmMode} (${smartisService.modelName})');
  stdout.writeln('  Router:    ${supervisor.router.model.modelSource} (${supervisor.router.model.schemaVersion})');
  if (supervisorConfig.tier1LlmUrl != null) {
    stdout.writeln('  Tier1 URL: ${SmartisSupervisorConfig.sanitizeUrlForLog(supervisorConfig.tier1LlmUrl!)}');
  }
  if (supervisorConfig.tier2LlmUrl != null) {
    stdout.writeln('  Tier2 URL: ${SmartisSupervisorConfig.sanitizeUrlForLog(supervisorConfig.tier2LlmUrl!)}');
  }
  if (supervisorConfig.tier3CloudUrl != null) {
    stdout.writeln('  Tier3 URL: ${SmartisSupervisorConfig.sanitizeUrlForLog(supervisorConfig.tier3CloudUrl!)} (opt-in=${options.allowCloudEscalation})');
  }

  if (options.printQr) {
    final offer = await server.createPairingOffer(
      boundActorId: ownerUserId,
      ttl: const Duration(minutes: 5),
    );
    stdout.writeln('');
    stdout.writeln('=== SMARTIS / SyncV1 Pairing Offer (valid 5 min) ===');
    stdout.writeln('Bound Actor: $ownerUserId');
    stdout.writeln('QR URI:      ${offer.encodeUri()}');
    stdout.writeln('Fingerprint: ${identity.fingerprintSha256.substring(0, 16)}');
    stdout.writeln('====================================================');
  }

  final shutdownCompleter = Completer<void>();
  void triggerShutdown(ProcessSignal signal) {
    if (!shutdownCompleter.isCompleted) {
      stdout.writeln('\nShutting down SMARTIS Local Host ($signal)...');
      shutdownCompleter.complete();
    }
  }

  final sigIntSub = ProcessSignal.sigint.watch().listen(triggerShutdown);
  StreamSubscription<ProcessSignal>? sigTermSub;
  if (!Platform.isWindows) {
    sigTermSub = ProcessSignal.sigterm.watch().listen(triggerShutdown);
  }

  await shutdownCompleter.future;
  await sigIntSub.cancel();
  await sigTermSub?.cancel();
  await server.close();
  await storage.close();
  stdout.writeln('SMARTIS Local Host stopped cleanly.');
}

InternetAddress _resolveBindAddress(String host) {
  final trimmed = host.trim();
  if (trimmed == '0.0.0.0' || trimmed == '*') {
    return InternetAddress.anyIPv4;
  }
  if (trimmed == '127.0.0.1' || trimmed.toLowerCase() == 'localhost') {
    return InternetAddress.loopbackIPv4;
  }
  return InternetAddress(trimmed);
}

Future<String> _detectLanIpv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (!addr.isLoopback && !addr.isLinkLocal) {
          return addr.address;
        }
      }
    }
  } catch (_) {
    // Fallback to loopback when no LAN interface is active.
  }
  return '127.0.0.1';
}

final class _HostKeys {
  final String deviceId;
  final String signerKeyId;
  final String signerSecret;
  final List<int> identitySeed;

  const _HostKeys({
    required this.deviceId,
    required this.signerKeyId,
    required this.signerSecret,
    required this.identitySeed,
  });
}

Future<_HostKeys> _loadOrCreateHostKeys(File file) async {
  if (await file.exists()) {
    final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    return _HostKeys(
      deviceId: decoded['deviceId'] as String,
      signerKeyId: decoded['signerKeyId'] as String,
      signerSecret: decoded['signerSecret'] as String,
      identitySeed: base64Decode(decoded['identitySeedBase64'] as String),
    );
  }
  final rng = math.Random.secure();
  List<int> randBytes(int n) => List<int>.generate(n, (_) => rng.nextInt(256));
  String randHex(int n) =>
      randBytes(n).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  final keys = _HostKeys(
    deviceId: 'smartis-host-${randHex(4)}',
    signerKeyId: 'host-hmac-v1',
    signerSecret: randHex(32),
    identitySeed: randBytes(32),
  );
  await file.parent.create(recursive: true);
  await file.writeAsString(
    jsonEncode(<String, Object?>{
      'deviceId': keys.deviceId,
      'signerKeyId': keys.signerKeyId,
      'signerSecret': keys.signerSecret,
      'identitySeedBase64': base64Encode(keys.identitySeed),
    }),
    flush: true,
  );
  return keys;
}

final class _CliOptions {
  static const String usage = '''
InventoryOS SMARTIS Local Host (Pure Dart SyncV1 + Qwen3-4B CP1 Bridge)

Usage:
  smartis_host [options]

Options:
  --data-dir <path>        Persistent SQLite & proposal storage directory
                           (default: ./data/smartis_host)
  --host <ip>              Bind IP address (default: 0.0.0.0)
  --port <port>            HTTP/WebSocket listen port (default: 4787)
  --advertise-host <ip>    LAN IP advertised in QR pairing offers (default: auto)
  --host-name <name>       Display name for this host (default: InventoryOS SMARTIS Host)
  --llm-url <url>               Alias for --tier2-llm-url (backward-compatible)
  --tier1-llm-url <url>         Tier 1 small local LLM base URL
  --tier2-llm-url <url>         Tier 2 heavy local LLM base URL (e.g. http://127.0.0.1:8080)
  --tier3-cloud-url <url>       Tier 3 opt-in cloud LLM URL (HTTPS required if non-loopback)
  --allow-cloud-escalation      Enable opt-in Tier 3 cloud escalation (default: disabled)
  --router-model <path>         Path to supervisor_router_v1.json (optional; embedded fallback)
  --tier1-min-confidence <num>  Min Tier 1 confidence before Tier 2 escalation (default: 0.78)
  --llm-model <name>            GGUF model name (default: smartis-qwen3-4b-cp1)
  --print-qr                    Print a 5-minute QR pairing URI on startup
  -h, --help                    Show this help message and exit
''';

  final String dataDir;
  final String host;
  final int port;
  final String? advertiseHost;
  final String hostName;
  final String? llmUrl;
  final String? tier1LlmUrl;
  final String? tier2LlmUrl;
  final String? tier3CloudUrl;
  final bool allowCloudEscalation;
  final String? routerModelPath;
  final double tier1MinConfidence;
  final String llmModel;
  final bool printQr;
  final bool showHelp;
  final String? parseError;

  const _CliOptions({
    required this.dataDir,
    required this.host,
    required this.port,
    required this.advertiseHost,
    required this.hostName,
    required this.llmUrl,
    required this.tier1LlmUrl,
    required this.tier2LlmUrl,
    required this.tier3CloudUrl,
    required this.allowCloudEscalation,
    required this.routerModelPath,
    required this.tier1MinConfidence,
    required this.llmModel,
    required this.printQr,
    required this.showHelp,
    this.parseError,
  });

  static _CliOptions parse(List<String> args) {
    var dataDir = './data/smartis_host';
    var host = '0.0.0.0';
    var port = SmartisHostServer.defaultPort;
    String? advertiseHost;
    var hostName = 'InventoryOS SMARTIS Host';
    String? llmUrl;
    String? tier1LlmUrl;
    String? tier2LlmUrl;
    String? tier3CloudUrl;
    var allowCloudEscalation = false;
    String? routerModelPath;
    var tier1MinConfidence = 0.78;
    var llmModel = 'smartis-qwen3-4b-cp1';
    var printQr = false;
    var showHelp = false;

    String? nextValue(int idx, String flag) {
      if (idx + 1 >= args.length) return null;
      return args[idx + 1];
    }

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      switch (arg) {
        case '-h':
        case '--help':
          showHelp = true;
        case '--print-qr':
          printQr = true;
        case '--allow-cloud-escalation':
          allowCloudEscalation = true;
        case '--data-dir':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --data-dir');
          dataDir = v;
          i++;
        case '--host':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --host');
          host = v;
          i++;
        case '--port':
          final v = nextValue(i, arg);
          final parsed = v == null ? null : int.tryParse(v);
          if (parsed == null || parsed < 0 || parsed > 65535) {
            return _error('Invalid --port value: $v');
          }
          port = parsed;
          i++;
        case '--advertise-host':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --advertise-host');
          advertiseHost = v;
          i++;
        case '--host-name':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --host-name');
          hostName = v;
          i++;
        case '--llm-url':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --llm-url');
          final uri = Uri.tryParse(v);
          if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
            return _error('Invalid --llm-url: $v');
          }
          llmUrl = v;
          i++;
        case '--tier1-llm-url':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --tier1-llm-url');
          final uri = Uri.tryParse(v);
          if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
            return _error('Invalid --tier1-llm-url: $v');
          }
          tier1LlmUrl = v;
          i++;
        case '--tier2-llm-url':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --tier2-llm-url');
          final uri = Uri.tryParse(v);
          if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
            return _error('Invalid --tier2-llm-url: $v');
          }
          tier2LlmUrl = v;
          i++;
        case '--tier3-cloud-url':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --tier3-cloud-url');
          final uri = Uri.tryParse(v);
          if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
            return _error('Invalid --tier3-cloud-url: $v');
          }
          try {
            SmartisSupervisorConfig.validateTier3CloudUrl(uri);
          } on DomainError catch (err) {
            return _error(err.message);
          }
          tier3CloudUrl = v;
          i++;
        case '--router-model':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --router-model');
          routerModelPath = v;
          i++;
        case '--tier1-min-confidence':
          final v = nextValue(i, arg);
          final parsed = v == null ? null : double.tryParse(v);
          if (parsed == null || !parsed.isFinite || parsed < 0.0 || parsed > 1.0) {
            return _error('Invalid --tier1-min-confidence: $v (expected 0.0..1.0)');
          }
          tier1MinConfidence = parsed;
          i++;
        case '--llm-model':
          final v = nextValue(i, arg);
          if (v == null) return _error('Missing value for --llm-model');
          llmModel = v;
          i++;
        default:
          return _error('Unknown argument: $arg');
      }
    }

    return _CliOptions(
      dataDir: dataDir,
      host: host,
      port: port,
      advertiseHost: advertiseHost,
      hostName: hostName,
      llmUrl: llmUrl,
      tier1LlmUrl: tier1LlmUrl,
      tier2LlmUrl: tier2LlmUrl,
      tier3CloudUrl: tier3CloudUrl,
      allowCloudEscalation: allowCloudEscalation,
      routerModelPath: routerModelPath,
      tier1MinConfidence: tier1MinConfidence,
      llmModel: llmModel,
      printQr: printQr,
      showHelp: showHelp,
    );
  }

  static _CliOptions _error(String msg) => _CliOptions(
        dataDir: './data/smartis_host',
        host: '0.0.0.0',
        port: SmartisHostServer.defaultPort,
        advertiseHost: null,
        hostName: 'InventoryOS SMARTIS Host',
        llmUrl: null,
        tier1LlmUrl: null,
        tier2LlmUrl: null,
        tier3CloudUrl: null,
        allowCloudEscalation: false,
        routerModelPath: null,
        tier1MinConfidence: 0.78,
        llmModel: 'smartis-qwen3-4b-cp1',
        printQr: false,
        showHelp: false,
        parseError: msg,
      );
}
