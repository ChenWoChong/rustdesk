import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/connection_page.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_test/flutter_test.dart' hide isMacOS;
import 'package:provider/provider.dart';

class _OutgoingClient extends Fake implements RustdeskImpl {
  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';
  @override
  Future<String> mainHandleRelayId({required String id, dynamic hint}) async =>
      id;
  @override
  String mainGetAppNameSync({dynamic hint}) => 'RustDesk';
  @override
  String mainGetPeerSync({required String id, dynamic hint}) => '{"info":{}}';
  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      '';
  @override
  bool isOutgoingOnly({dynamic hint}) => true;
  @override
  bool isDisableAb({dynamic hint}) => true;
  @override
  bool isDisableGroupPanel({dynamic hint}) => true;
  @override
  bool mainIsOptionFixed({required String key, dynamic hint}) => false;
  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      k == kOptionPeerTabVisible ? '[false,false,false,false,false]' : '';
  @override
  Future<void> setLocalFlutterOption(
      {required String k, required String v, dynamic hint}) async {}
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      '';
  @override
  Future<String> mainGetLastRemoteId({dynamic hint}) async => '';
  @override
  Future<void> mainLoadRecentPeers({dynamic hint}) async {}
  @override
  Future<void> mainLoadLanPeers({dynamic hint}) async {}
}

void main() {
  testWidgets('double-clicking a peer card on macOS requests fullscreen',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_OutgoingClient());
    await initGlobalFFI();
    desktopType = DesktopType.main;
    final peer = Peer.fromJson({'id': '123456789', 'platform': 'Linux'});
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.lightTheme,
      home: ChangeNotifierProvider.value(
        value: gFFI.peerTabModel,
        child: Scaffold(body: RecentPeerCard(peer: peer)),
      ),
    ));
    const channel = MethodChannel('mixin.one/flutter_multi_window');
    final requests = <Map>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'createWindow') {
        requests.add(jsonDecode(call.arguments));
        return 1;
      }
      return null;
    });
    addTearDown(() {
      desktopType = null;
      rustDeskWinManager.clearWindowType(WindowType.RemoteDesktop);
    });
    final card = find.byType(RecentPeerCard);
    await tester.tap(card);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(card);
    await tester.pump(const Duration(milliseconds: 80));

    expect(requests.single['id'], peer.id);
    expect(requests.single['fullscreen'], isTrue);
  }, skip: !isMacOS);

  testWidgets('refreshing recent peers keeps the remote ID caret',
      (tester) async {
    isTest = true;
    platformFFI.setBindingForTesting(_OutgoingClient());
    await initGlobalFFI();
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.lightTheme,
      home: ChangeNotifierProvider.value(
        value: gFFI.peerTabModel,
        child: const Scaffold(body: ConnectionPage()),
      ),
    ));
    final field = find.descendant(
        of: find.byType(RawAutocomplete<Peer>),
        matching: find.byType(TextField));
    await tester.showKeyboard(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'lhb');
    await platformFFI.tryHandle({'name': LoadEvent.recent, 'peers': '[]'});
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(field).controller!.selection,
        const TextSelection.collapsed(offset: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
