import '../modes/ui_mode.dart';
import 'app_locale.dart';

class AppStrings {
  const AppStrings(this.language);

  final AppLanguage language;

  String _t({required String uk, required String en, required String ru}) {
    return switch (language) {
      AppLanguage.uk => uk,
      AppLanguage.en => en,
      AppLanguage.ru => ru,
    };
  }

  String get appTitle => 'InventoryOS';
  String get settings => _t(uk: 'Налаштування', en: 'Settings', ru: 'Настройки');
  String get languageLabel => _t(uk: 'Мова', en: 'Language', ru: 'Язык');
  String get currencyLabel => _t(uk: 'Валюта', en: 'Currency', ru: 'Валюта');
  String get uiModeLabel => _t(uk: 'Режим інтерфейсу', en: 'Interface Mode', ru: 'Режим интерфейса');
  String get actorLabel => _t(uk: 'Активний оператор', en: 'Active Operator', ru: 'Активный оператор');
  String get themeLabel => _t(uk: 'Темна тема', en: 'Dark Theme', ru: 'Тёмная тема');
  String get close => _t(uk: 'Закрити', en: 'Close', ru: 'Закрыть');
  String get cancel => _t(uk: 'Скасувати', en: 'Cancel', ru: 'Отмена');
  String get save => _t(uk: 'Зберегти', en: 'Save', ru: 'Сохранить');
  String get create => _t(uk: 'Створити', en: 'Create', ru: 'Создать');
  String get apply => _t(uk: 'Застосувати', en: 'Apply', ru: 'Применить');
  String get delete => _t(uk: 'Видалити', en: 'Delete', ru: 'Удалить');
  String get restore => _t(uk: 'Відновити', en: 'Restore', ru: 'Восстановить');
  String get refresh => _t(uk: 'Оновити', en: 'Refresh', ru: 'Обновить');
  String get emptyState => _t(uk: 'Поки що порожньо', en: 'Nothing here yet', ru: 'Пока пусто');

  String modeName(UiMode mode) {
    return switch (mode) {
      UiMode.home => _t(uk: 'Дім / Особистий', en: 'Home / Personal', ru: 'Дом / Личный'),
      UiMode.warehouse => _t(uk: 'Склад / Оператор', en: 'Warehouse / Operator', ru: 'Склад / Оператор'),
      UiMode.pos => _t(uk: 'Мобільна каса (POS)', en: 'Mobile POS', ru: 'Мобильная касса (POS)'),
      UiMode.manager => _t(uk: 'Менеджер / Аудит', en: 'Manager / Audit', ru: 'Менеджер / Аудит'),
    };
  }

  String modeSubtitle(UiMode mode) {
    return switch (mode) {
      UiMode.home => _t(
          uk: 'Спокійний огляд, швидке додавання в Кошик і пошук',
          en: 'Calm overview, 1-tap Bucket capture, quick search',
          ru: 'Спокойный обзор, быстрый захват в Корзину и поиск',
        ),
      UiMode.warehouse => _t(
          uk: 'Сканер на першому плані та швидкі складські операції',
          en: 'Large Scan CTA and rapid warehouse stock operations',
          ru: 'Крупный сканер и быстрые складские операции',
        ),
      UiMode.pos => _t(
          uk: 'Зміна касира, 2-tap оплата, ПРРО е-чек, знижки та повернення',
          en: 'Cashier shift, 2-tap checkout, PRRO e-receipt, discounts & refunds',
          ru: 'Смена кассира, 2-tap оплата, ПРРО е-чек, скидки и возвраты',
        ),
      UiMode.manager => _t(
          uk: 'Черга розбіжностей, аудит, перевірка цілісності та бекапи',
          en: 'Discrepancy/conflict queue, audit trail, integrity & backups',
          ru: 'Очередь расхождений, аудит, проверка целостности и бэкапы',
        ),
    };
  }

  // Navigation labels
  String get navOverview => _t(uk: 'Огляд', en: 'Overview', ru: 'Обзор');
  String get navHierarchy => _t(uk: 'Ієрархія', en: 'Hierarchy', ru: 'Иерархия');
  String get navBucket => _t(uk: 'Кошик', en: 'Bucket', ru: 'Корзина');
  String get navSearch => _t(uk: 'Пошук', en: 'Search', ru: 'Поиск');
  String get navTrash => _t(uk: 'Смітник', en: 'Trash', ru: 'Удалённые');
  String get navScan => _t(uk: 'Сканер', en: 'Scanner', ru: 'Сканер');
  String get navOperations => _t(uk: 'Операції', en: 'Operations', ru: 'Операции');
  String get navStock => _t(uk: 'Залишки', en: 'Stock', ru: 'Остатки');
  String get navTasks => _t(uk: 'Задачі', en: 'Tasks', ru: 'Задачи');
  String get navAudit => _t(uk: 'Аудит', en: 'Audit', ru: 'Аудит');
  String get navIntegrity => _t(uk: 'Цілісність', en: 'Integrity', ru: 'Целостность');
  String get navBackup => _t(uk: 'Бекап', en: 'Backup', ru: 'Бэкап');
  String get navPos => _t(uk: 'Каса', en: 'POS', ru: 'Касса');

  // Quick capture & Bucket
  String get quickCaptureHint => _t(
        uk: 'Швидко записати річ у Кошик (розібрати пізніше)...',
        en: 'Quick capture into Bucket (sort later)...',
        ru: 'Быстро записать в Корзину (разобрать позже)...',
      );
  String get addToBucket => _t(uk: 'У Кошик', en: 'Add to Bucket', ru: 'В Корзину');
  String get placeIntoHierarchy => _t(uk: 'Розмістити в ієрархію', en: 'Place in Hierarchy', ru: 'Разместить в иерархию');
  String get bucketSubtitle => _t(
        uk: 'Речі, зафіксовані за 3 секунди — розкладіть у вузли в 1 дотик',
        en: '3-second captures — sort into storage nodes in 1 tap',
        ru: 'Зафиксировано за 3 секунды — разложите по узлам в 1 касание',
      );
  String get moveToTrash => _t(uk: 'У смітник', en: 'Move to Trash', ru: 'В удалённые');
  String get trashReasonLabel => _t(uk: 'Причина видалення', en: 'Deletion reason', ru: 'Причина удаления');
  String get restoreItem => _t(uk: 'Відновити з кошика', en: 'Restore item', ru: 'Восстановить');

  // Hierarchy
  String get rootNodes => _t(uk: 'Кореневі локації', en: 'Root Locations', ru: 'Корневые локации');
  String get addNode => _t(uk: 'Новий вузол', en: 'New Node', ru: 'Новый узел');
  String get nodeNameLabel => _t(uk: 'Назва вузла', en: 'Node name', ru: 'Название узла');
  String get nodeKindLabel => _t(uk: 'Тип вузла', en: 'Node kind', ru: 'Тип узла');
  String get nodeCodeLabel => _t(uk: 'Код вузла (опц.)', en: 'Node code (opt.)', ru: 'Код узла (опц.)');
  String get childNodes => _t(uk: 'Дочірні вузли', en: 'Child Nodes', ru: 'Дочерние узлы');
  String get placementsHere => _t(uk: 'Розміщення тут', en: 'Placements here', ru: 'Размещения здесь');

  String nodeKindName(String kind) {
    return switch (kind) {
      'warehouse' => _t(uk: 'Склад', en: 'Warehouse', ru: 'Склад'),
      'room' => _t(uk: 'Кімната', en: 'Room', ru: 'Комната'),
      'zone' => _t(uk: 'Зона', en: 'Zone', ru: 'Зона'),
      'rack' => _t(uk: 'Стелаж', en: 'Rack', ru: 'Стеллаж'),
      'shelf' => _t(uk: 'Полиця', en: 'Shelf', ru: 'Полка'),
      'bin' => _t(uk: 'Комірка', en: 'Bin', ru: 'Ячейка'),
      'box' => _t(uk: 'Коробка', en: 'Box', ru: 'Коробка'),
      'container' => _t(uk: 'Контейнер', en: 'Container', ru: 'Контейнер'),
      'device' => _t(uk: 'Пристрій', en: 'Device', ru: 'Устройство'),
      _ => kind,
    };
  }

  String localizeUnit(String unit) {
    final normalized = unit.trim().toLowerCase();
    return switch (normalized) {
      'each' || 'ea' || 'pcs' || 'unit' => _t(uk: 'шт', en: 'pcs', ru: 'шт'),
      _ => unit,
    };
  }

  // Warehouse operations (all 9!)
  String get opReceive => _t(uk: 'Приймання', en: 'Receive', ru: 'Приёмка');
  String get opPlace => _t(uk: 'Розмістити', en: 'Place', ru: 'Разместить');
  String get opMove => _t(uk: 'Перемістити', en: 'Move', ru: 'Переместить');
  String get opSplit => _t(uk: 'Розділити', en: 'Split', ru: 'Разделить');
  String get opReserve => _t(uk: 'Резерв', en: 'Reserve', ru: 'Резерв');
  String get opRelease => _t(uk: 'Зняти резерв', en: 'Release', ru: 'Снять резерв');
  String get opFulfill => _t(uk: 'Відвантажити', en: 'Fulfill', ru: 'Отгрузить');
  String get opConsume => _t(uk: 'Списати', en: 'Consume', ru: 'Списать');
  String get opCount => _t(uk: 'Інвентаризація', en: 'Count', ru: 'Инвентаризация');

  String get quantityLabel => _t(uk: 'Кількість', en: 'Quantity', ru: 'Количество');
  String get expectedLabel => _t(uk: 'Очікувано', en: 'Expected', ru: 'Ожидается');
  String get countedLabel => _t(uk: 'Фактично', en: 'Counted', ru: 'Фактически');
  String get itemLabel => _t(uk: 'Товар / Обʼєкт', en: 'Item', ru: 'Товар / Объект');
  String get skuLabel => _t(uk: 'SKU / Артикул', en: 'SKU', ru: 'SKU / Артикул');
  String get unitPriceLabel => _t(uk: 'Ціна за од.', en: 'Unit price', ru: 'Цена за ед.');
  String get sourceNodeLabel => _t(uk: 'Звідки', en: 'From node', ru: 'Откуда');
  String get targetNodeLabel => _t(uk: 'Куди', en: 'Target node', ru: 'Куда');
  String get reservationLabel => _t(uk: 'Резервація', en: 'Reservation', ru: 'Резервация');
  String get noteLabel => _t(uk: 'Примітка', en: 'Note', ru: 'Примечание');
  String get availableQty => _t(uk: 'Доступно', en: 'Available', ru: 'Доступно');
  String get reservedQty => _t(uk: 'В резерві', en: 'Reserved', ru: 'В резерве');

  // Scanner & Codes & OCR
  String get scanCta => _t(uk: 'СКАНУВАТИ QR / ШТРИХ-КОД', en: 'SCAN QR / BARCODE', ru: 'СКАНИРОВАТЬ QR / ШТРИХ-КОД');
  String get manualScanHint => _t(
        uk: 'Введіть або змоделюйте код (QR / EAN / SKU)...',
        en: 'Enter or simulate code (QR / EAN / SKU)...',
        ru: 'Введите или смоделируйте код (QR / EAN / SKU)...',
      );
  String get resolveCode => _t(uk: 'Знайти код', en: 'Resolve Code', ru: 'Найти код');
  String get assignCode => _t(uk: 'Привʼязати код', en: 'Assign Code', ru: 'Привязать код');
  String get revokeCode => _t(uk: 'Відкликати код', en: 'Revoke Code', ru: 'Отозвать код');
  String get scanMatched => _t(uk: 'Код розпізнано', en: 'Code Resolved', ru: 'Код распознан');
  String get scanNotFound => _t(uk: 'Код не привʼязано', en: 'Code Not Bound', ru: 'Код не привязан');
  String get desktopScannerNote => _t(
        uk: 'Режим камери активний на Android/iOS. На ПК використовуйте ручне поле або USB-сканер.',
        en: 'Live camera active on Android/iOS. Use manual input or USB barcode wedge on desktop.',
        ru: 'Камера активна на Android/iOS. На ПК используйте ручной ввод или USB-сканер.',
      );
  String get ocrCapture => _t(uk: 'Фото + OCR', en: 'Photo + OCR', ru: 'Фото + OCR');
  String get ocrDesktopFallback => _t(
        uk: 'Локальний ML Kit OCR працює на Android/iOS; на ПК збережено фото з ручним редагуванням тексту.',
        en: 'On-device ML Kit OCR runs on Android/iOS; desktop mode attaches photo with manual text edit.',
        ru: 'Локальный ML Kit OCR работает на Android/iOS; на ПК сохранено фото с ручным вводом текста.',
      );

  // Search, Tags, Saved Views
  String get searchHint => _t(
        uk: 'Миттєвий пошук товарів, SKU, вузлів, тегів...',
        en: 'Instant search items, SKU, nodes, tags...',
        ru: 'Мгновенный поиск товаров, SKU, узлов, тегов...',
      );
  String get tagsTitle => _t(uk: 'Теги', en: 'Tags', ru: 'Теги');
  String get addTag => _t(uk: 'Додати тег', en: 'Add Tag', ru: 'Добавить тег');
  String get savedViewsTitle => _t(uk: 'Збережені вигляди', en: 'Saved Views', ru: 'Сохранённые виды');
  String get saveCurrentView => _t(uk: 'Зберегти поточний фільтр', en: 'Save Current Filter', ru: 'Сохранить фильтр');

  // Mobile POS Shell
  String get posBanner => _t(
        uk: 'Мобільна каса — превʼю Phase 4 на реальному ядрі змін і продажів',
        en: 'Mobile POS — Phase 4 shell wired to real core Shift & Sale domain',
        ru: 'Мобильная касса — превью Phase 4 на реальном ядре смен и продаж',
      );
  String get openShift => _t(uk: 'Відкрити зміну', en: 'Open Shift', ru: 'Открыть смену');
  String get closeShift => _t(uk: 'Закрити зміну', en: 'Close Shift', ru: 'Закрыть смену');
  String get shiftOpen => _t(uk: 'Зміна відкрита', en: 'Shift Open', ru: 'Смена открыта');
  String get shiftClosed => _t(uk: 'Зміна закрита', en: 'Shift Closed', ru: 'Смена закрыта');
  String get scanToCart => _t(uk: 'Скан у чек', en: 'Scan to Cart', ru: 'Скан в чек');
  String get dryRunSale => _t(uk: 'Пробний чек (Dry-Run)', en: 'Dry-Run Cart Check', ru: 'Пробный чек (Dry-Run)');
  String get completeSale => _t(uk: 'Провести продаж (атомарно)', en: 'Complete Sale (Atomic)', ru: 'Провести продажу (атомарно)');
  String get posCartTotal => _t(uk: 'Разом у чеку', en: 'Cart Total', ru: 'Итого в чеке');

  // Manager: Tasks, Audit, Integrity, Backup
  String get openTasks => _t(uk: 'Відкриті задачі та конфлікти', en: 'Open Tasks & Conflicts', ru: 'Открытые задачи и конфликты');
  String get auditTrail => _t(uk: 'Журнал подій (Append-Only)', en: 'Audit Trail (Append-Only)', ru: 'Журнал событий (Append-Only)');
  String get integrityCheck => _t(uk: 'Перевірка цілісності та підписів', en: 'Integrity & Tamper Check', ru: 'Проверка целостности и подписей');
  String get runIntegrityCheck => _t(uk: 'Перевірити ланцюг SHA-256', en: 'Run SHA-256 Chain Verify', ru: 'Проверить цепочку SHA-256');
  String get integrityValid => _t(uk: 'Цілісність підтверджено (OK)', en: 'Integrity Verified (OK)', ru: 'Целостность подтверждена (OK)');
  String get integrityFailed => _t(uk: 'ВИЯВЛЕНО ПОРУШЕННЯ ЦІЛІСНОСТІ', en: 'INTEGRITY TAMPER DETECTED', ru: 'ОБНАРУЖЕНО НАРУШЕНИЕ ЦЕЛОСТНОСТИ');
  String get exportJsonBackup => _t(uk: 'Експорт JSON бекапу', en: 'Export JSON Backup', ru: 'Экспорт JSON бэкапа');
  String get importJsonBackup => _t(uk: 'Відновити з JSON бекапу', en: 'Restore JSON Backup', ru: 'Восстановить из JSON бэкапа');
  String get backupPayloadLabel => _t(uk: 'JSON вміст бекапу', en: 'Backup JSON payload', ru: 'JSON содержимое бэкапа');
  String get eventsCountLabel => _t(uk: 'Подій у SQLite', en: 'SQLite Events', ru: 'Событий в SQLite');
  String get itemsCountLabel => _t(uk: 'Позицій', en: 'Items', ru: 'Позиций');
  String get nodesCountLabel => _t(uk: 'Вузлів', en: 'Nodes', ru: 'Узлов');
  String get bucketCountLabel => _t(uk: 'У кошику', en: 'In Bucket', ru: 'В корзине');
  String get tasksCountLabel => _t(uk: 'Задач', en: 'Tasks', ru: 'Задач');

  // Phase 2: Local-First Sync, Devices, Pairing, E2EE & Conflicts (Zero Raw Jargon)
  String get navSync => _t(uk: 'Синхр.', en: 'Sync', ru: 'Синхр.');
  String get navConflicts => _t(uk: 'Конфлікти', en: 'Conflicts', ru: 'Конфликты');
  String get syncTitle => _t(
        uk: 'Синхронізація та пристрої',
        en: 'Sync & Devices',
        ru: 'Синхронизация и устройства',
      );
  String get syncSubtitle => _t(
        uk: 'Локальний обмін напряму між пристроями по Wi-Fi та Bluetooth без хмари',
        en: 'Direct local-first sync over Wi-Fi and Bluetooth with no cloud required',
        ru: 'Прямой локальный обмен между устройствами по Wi-Fi и Bluetooth без облака',
      );

  String get syncStatusOffline => _t(uk: 'Офлайн', en: 'Offline', ru: 'Офлайн');
  String get syncStatusSyncing => _t(uk: 'Синхронізація...', en: 'Syncing...', ru: 'Синхронизация...');
  String get syncStatusSynced => _t(uk: 'Синхронізовано', en: 'Synced', ru: 'Синхронизировано');
  String get syncStatusBleNearby => _t(
        uk: 'Bluetooth / BLE поруч',
        en: 'Bluetooth / BLE nearby',
        ru: 'Bluetooth / BLE рядом',
      );
  String get syncStatusWifiLan => _t(
        uk: 'Wi-Fi LAN активний',
        en: 'Wi-Fi LAN active',
        ru: 'Wi-Fi LAN активен',
      );
  String get syncTransportWifi => _t(uk: 'Wi-Fi LAN', en: 'Wi-Fi LAN', ru: 'Wi-Fi LAN');
  String get syncTransportBle => _t(uk: 'Bluetooth / BLE', en: 'Bluetooth / BLE', ru: 'Bluetooth / BLE');
  String get syncTransportWifiAndBle => _t(uk: 'Wi-Fi + BLE', en: 'Wi-Fi + BLE', ru: 'Wi-Fi + BLE');
  String get syncTransportWifiShort => 'Wi-Fi';
  String get syncTransportBleShort => 'BLE';
  String get syncUpgradedToWifi => _t(
        uk: 'Оновлено до Wi-Fi LAN',
        en: 'Upgraded to Wi-Fi LAN',
        ru: 'Переключено на Wi-Fi LAN',
      );
  String get syncBleFallbackActive => _t(
        uk: 'Автономний режим Bluetooth / BLE',
        en: 'Routerless Bluetooth / BLE mode',
        ru: 'Автономный режим Bluetooth / BLE',
      );

  String syncDevicesNearbyCount(int count) {
    return switch (language) {
      AppLanguage.uk => count == 1
          ? '1 пристрій поруч'
          : (count >= 2 && count <= 4 ? '$count пристрої поруч' : '$count пристроїв поруч'),
      AppLanguage.en => count == 1 ? '1 device nearby' : '$count devices nearby',
      AppLanguage.ru => count == 1
          ? '1 устройство рядом'
          : (count >= 2 && count <= 4 ? '$count устройства рядом' : '$count устройств рядом'),
    };
  }

  String syncSyncedWithPeers(int peerCount) {
    if (peerCount <= 0) return syncStatusSynced;
    return '$syncStatusSynced · ${syncDevicesNearbyCount(peerCount)}';
  }

  String syncConflictAttention(int count) {
    return switch (language) {
      AppLanguage.uk => count == 1
          ? 'Потрібна увага: 1 конфлікт'
          : (count >= 2 && count <= 4
              ? 'Потрібна увага: $count конфлікти'
              : 'Потрібна увага: $count конфліктів'),
      AppLanguage.en => count == 1
          ? 'Needs attention: 1 conflict'
          : 'Needs attention: $count conflicts',
      AppLanguage.ru => count == 1
          ? 'Требуется внимание: 1 конфликт'
          : (count >= 2 && count <= 4
              ? 'Требуется внимание: $count конфликта'
              : 'Требуется внимание: $count конфликтов'),
    };
  }

  String get syncOpenDevices => _t(uk: 'Пристрої', en: 'Devices', ru: 'Устройства');
  String get syncOpenConflicts => _t(uk: 'Переглянути', en: 'Review', ru: 'Открыть');

  // Local Sync Host & Pairing
  String get localHostSection => _t(
        uk: 'Локальний вузол синхронізації',
        en: 'Local Sync Host',
        ru: 'Локальный узел синхронизации',
      );
  String get localHostRunning => _t(
        uk: 'Прийом підключень увімкнено',
        en: 'Accepting local connections',
        ru: 'Приём подключений включён',
      );
  String get localHostStopped => _t(
        uk: 'Локальний сервер зупинено',
        en: 'Local host stopped',
        ru: 'Локальный сервер остановлен',
      );
  String get startLocalHost => _t(
        uk: 'Увімкнути локальний вузол',
        en: 'Start Local Host',
        ru: 'Включить локальный узел',
      );
  String get stopLocalHost => _t(
        uk: 'Зупинити локальний вузол',
        en: 'Stop Local Host',
        ru: 'Остановить локальный узел',
      );
  String get showPairingQr => _t(
        uk: 'Показати QR для підключення',
        en: 'Show Pairing QR',
        ru: 'Показать QR для подключения',
      );
  String get pairDeviceQr => _t(
        uk: 'Підключити пристрій (QR)',
        en: 'Pair Device',
        ru: 'Подключить устройство (QR)',
      );
  String get pairingQrTitle => _t(
        uk: 'QR для підключення пристрою',
        en: 'Device Pairing QR',
        ru: 'QR для подключения устройства',
      );
  String get pairingQrSubtitle => _t(
        uk: 'Відскануйте цей код на іншому пристрої для захищеного локального обміну',
        en: 'Scan this code on another device for secure local pairing',
        ru: 'Отсканируйте этот код на другом устройстве для защищённого обмена',
      );
  String pairingExpiresIn(int seconds) {
    final mins = seconds ~/ 60;
    final rem = seconds % 60;
    final formatted = '${mins.toString().padLeft(2, '0')}:${rem.toString().padLeft(2, '0')}';
    return _t(
      uk: 'Дійсний ще $formatted',
      en: 'Expires in $formatted',
      ru: 'Действителен ещё $formatted',
    );
  }

  String get pairingExpired => _t(
        uk: 'Термін дії QR минув — згенеруйте новий',
        en: 'QR code expired — generate a new one',
        ru: 'Срок действия QR истёк — создайте новый',
      );
  String get regenerateQr => _t(uk: 'Оновити QR', en: 'New QR', ru: 'Обновить QR');
  String get copyQrCode => _t(uk: 'Копіювати код', en: 'Copy Code', ru: 'Скопировать код');
  String get qrCopied => _t(
        uk: 'Код підключення скопійовано',
        en: 'Pairing code copied',
        ru: 'Код подключения скопирован',
      );
  String get pairPayloadHint => _t(
        uk: 'Вставте код підключення (inventoryos://pair?...)',
        en: 'Paste pairing code (inventoryos://pair?...)',
        ru: 'Вставьте код подключения (inventoryos://pair?...)',
      );
  String get pairConnectCta => _t(uk: 'Підключити', en: 'Connect', ru: 'Подключить');
  String get pairSuccess => _t(
        uk: 'Пристрій успішно підключено',
        en: 'Device paired successfully',
        ru: 'Устройство успешно подключено',
      );
  String get syncNow => _t(uk: 'Синхронізувати', en: 'Sync Now', ru: 'Синхронизировать');
  String get syncAllNow => _t(
        uk: 'Синхронізувати всі',
        en: 'Sync All',
        ru: 'Синхронизировать все',
      );
  String get syncCompleted => _t(
        uk: 'Синхронізацію завершено',
        en: 'Sync completed',
        ru: 'Синхронизация завершена',
      );
  String get revokeDevice => _t(
        uk: 'Відкликати доступ',
        en: 'Revoke Device',
        ru: 'Отозвать доступ',
      );
  String get deviceRevoked => _t(
        uk: 'Доступ пристрою відкликано',
        en: 'Device access revoked',
        ru: 'Доступ устройства отозван',
      );

  // Nearby & Paired Devices
  String get pairedDevicesSection => _t(
        uk: 'Підключені пристрої',
        en: 'Paired Devices',
        ru: 'Подключённые устройства',
      );
  String get nearbyDevicesSection => _t(
        uk: 'Пристрої поруч',
        en: 'Nearby Devices',
        ru: 'Устройства рядом',
      );
  String get noPairedDevices => _t(
        uk: 'Ще немає підключених пристроїв. Покажіть QR або відскануйте код іншого пристрою.',
        en: 'No paired devices yet. Show a pairing QR or scan another device.',
        ru: 'Пока нет подключённых устройств. Покажите QR или отсканируйте код другого устройства.',
      );
  String get noNearbyDevices => _t(
        uk: 'Пристроїв поруч не знайдено. Переконайтеся, що Wi-Fi або Bluetooth увімкнено.',
        en: 'No nearby devices discovered yet. Make sure Wi-Fi or Bluetooth is enabled.',
        ru: 'Устройств рядом не найдено. Убедитесь, что Wi-Fi или Bluetooth включены.',
      );
  String get scanNearby => _t(
        uk: 'Шукати поруч',
        en: 'Scan Nearby',
        ru: 'Найти рядом',
      );
  String get lastSyncedLabel => _t(
        uk: 'Остання синхронізація',
        en: 'Last synced',
        ru: 'Последняя синхронизация',
      );
  String get neverSyncedLabel => _t(
        uk: 'Ще не синхронізовано',
        en: 'Not synced yet',
        ru: 'Ещё не синхронизировано',
      );

  // Private Space E2EE
  String get e2eeSectionTitle => _t(
        uk: 'Приватні простори (E2EE)',
        en: 'Private Spaces (E2EE)',
        ru: 'Приватные пространства (E2EE)',
      );
  String get e2eeSectionSubtitle => _t(
        uk: 'Увімкніть наскрізне шифрування для вибраних локацій під час локального обміну',
        en: 'Protect selected storage locations with end-to-end encryption during peer sync',
        ru: 'Включите сквозное шифрование для выбранных локаций при локальном обмене',
      );
  String get e2eeBadge => _t(uk: 'E2EE Захищено', en: 'E2EE Protected', ru: 'E2EE Защищено');
  String get e2eeToggleLabel => _t(
        uk: 'Шифрувати простір',
        en: 'Encrypt space',
        ru: 'Шифровать пространство',
      );

  // Conflict Resolution Queue
  String get conflictsTitle => _t(
        uk: 'Конфлікти синхронізації',
        en: 'Sync Conflicts',
        ru: 'Конфликты синхронизации',
      );
  String get conflictsSubtitle => _t(
        uk: 'Одночасні офлайн-зміни, що потребують підтвердження менеджера',
        en: 'Concurrent offline changes awaiting manager confirmation',
        ru: 'Одновременные офлайн-изменения, требующие подтверждения менеджера',
      );
  String get noConflictsEmpty => _t(
        uk: 'Конфліктів синхронізації немає — усі пристрої узгоджені',
        en: 'No sync conflicts — all devices are consistent',
        ru: 'Конфликтов синхронизации нет — все устройства согласованы',
      );
  String get conflictItemLabel => _t(uk: 'Товар', en: 'Item', ru: 'Товар');
  String get conflictNodeLabel => _t(uk: 'Локація', en: 'Location', ru: 'Локация');
  String get conflictDeviceLabel => _t(uk: 'Пристрій', en: 'Competing device', ru: 'Устройство');
  String get conflictActorLabel => _t(uk: 'Оператор', en: 'Competing operator', ru: 'Оператор');
  String get conflictReasonLabel => _t(uk: 'Причина', en: 'Reason', ru: 'Причина');
  String get conflictResolveAction => _t(uk: 'Вирішити', en: 'Resolve', ru: 'Решить');
  String get conflictDismissAction => _t(uk: 'Відхилити', en: 'Dismiss', ru: 'Отклонить');
  String get conflictResolvedSnack => _t(
        uk: 'Конфлікт вирішено',
        en: 'Conflict resolved',
        ru: 'Конфликт решён',
      );
  String get conflictDismissedSnack => _t(
        uk: 'Конфлікт відхилено',
        en: 'Conflict dismissed',
        ru: 'Конфликт отклонён',
      );
  String get filterOpen => _t(uk: 'Відкриті', en: 'Open', ru: 'Открытые');
  String get filterResolved => _t(uk: 'Вирішені', en: 'Resolved', ru: 'Решённые');
  String get filterDismissed => _t(uk: 'Відхилені', en: 'Dismissed', ru: 'Отклонённые');

  // ---- PHASE 3: SMARTIS ASSISTANT & SIGNALS INBOX ----
  String get navSmartis => _t(uk: 'SMARTIS', en: 'SMARTIS', ru: 'SMARTIS');
  String get smartisTitle => _t(
        uk: 'SMARTIS Асистент',
        en: 'SMARTIS Assistant',
        ru: 'SMARTIS Ассистент',
      );
  String get smartisAssistantTab => _t(
        uk: 'Асистент',
        en: 'Assistant',
        ru: 'Ассистент',
      );
  String get smartisSignalsTab => _t(
        uk: 'Сигнали',
        en: 'Signals',
        ru: 'Сигналы',
      );
  String get smartisModeHostAi => _t(
        uk: 'SMARTIS Host (AI)',
        en: 'SMARTIS Host (AI)',
        ru: 'SMARTIS Host (AI)',
      );
  String get smartisModeHostDeterministic => _t(
        uk: 'SMARTIS Host (Офлайн-парсер)',
        en: 'SMARTIS Host (Offline Parser)',
        ru: 'SMARTIS Host (Офлайн-парсер)',
      );
  String get smartisModeOffline => _t(
        uk: 'Офлайн-парсер',
        en: 'Offline Parser',
        ru: 'Офлайн-парсер',
      );
  String get smartisPairHostCta => _t(
        uk: 'Підключити хост (QR)',
        en: 'Pair Host (QR)',
        ru: 'Подключить хост (QR)',
      );
  String get smartisReconnectHostCta => _t(
        uk: 'Перевірити хост',
        en: 'Check Host',
        ru: 'Проверить хост',
      );
  String get smartisHostConnectedHint => _t(
        uk: 'Локальний SMARTIS Host підключено. Усі дії виконуються лише після вашого підтвердження.',
        en: 'Local SMARTIS Host connected. No inventory changes happen before your confirmation.',
        ru: 'Локальный SMARTIS Host подключён. Все действия выполняются только после подтверждения.',
      );
  String get smartisOfflineHint => _t(
        uk: 'Працює локальний офлайн-парсер (UK / EN / RU) без інтернету. Підключіть SMARTIS Host для локального AI.',
        en: 'Running local offline parser (UK / EN / RU). Pair a SMARTIS Host for local AI reasoning.',
        ru: 'Работает локальный офлайн-парсер (UK / EN / RU). Подключите SMARTIS Host для локального AI.',
      );
  String get smartisFailOpenBanner => _t(
        uk: 'SMARTIS Host недоступний — автоматично перемкнуто на локальний офлайн-парсер.',
        en: 'SMARTIS Host unreachable — seamlessly switched to local offline parser.',
        ru: 'SMARTIS Host недоступен — автоматический переход на локальный офлайн-парсер.',
      );
  String get smartisCommandHint => _t(
        uk: 'Команда українською, EN або RU (напр.: прийми 5 ... в ...)',
        en: 'Command in UK, EN, or RU (e.g. receive 5 ... in ...)',
        ru: 'Команда на UK, EN или RU (напр.: прими 5 ... в ...)',
      );
  String get smartisInterpretCta => _t(
        uk: 'Розібрати',
        en: 'Interpret',
        ru: 'Разобрать',
      );
  String get smartisOcrButton => _t(
        uk: 'Фото / OCR',
        en: 'Photo / OCR',
        ru: 'Фото / OCR',
      );
  String get smartisOcrPrefilledSnack => _t(
        uk: 'Текст із фото додано до чернетки SMARTIS',
        en: 'Recognized photo text pre-filled into SMARTIS draft',
        ru: 'Текст с фото добавлен в черновик SMARTIS',
      );
  String get smartisOcrDesktopFallbackSnack => _t(
        uk: 'Фото додано. На десктопі введіть або відредагуйте команду вручну.',
        en: 'Photo attached. On desktop, review or type the command manually.',
        ru: 'Фото добавлено. На десктопе введите или отредактируйте команду вручную.',
      );
  String get smartisQuickCommandsTitle => _t(
        uk: 'Швидкі команди',
        en: 'Quick commands',
        ru: 'Быстрые команды',
      );

  // Proposal Preview Card
  String get smartisProposalPreviewTitle => _t(
        uk: 'Попередній перегляд пропозиції',
        en: 'Proposal Preview',
        ru: 'Предпросмотр предложения',
      );
  String get smartisNoMutationYetNotice => _t(
        uk: 'Залишки ще не змінено — підтвердіть дію для запису в базу.',
        en: 'Inventory has NOT been modified yet — confirm to apply.',
        ru: 'Остатки ещё не изменены — подтвердите действие для записи.',
      );
  String get smartisHighRiskWarning => _t(
        uk: 'Підвищений ризик: деструктивна, масова або фінансова операція. Перевірте перед підтвердженням.',
        en: 'High-impact operation: destructive, bulk, or financial action. Verify before confirming.',
        ru: 'Повышенный риск: деструктивная, массовая или финансовая операция. Проверьте перед подтверждением.',
      );
  String get smartisConfirmCta => _t(
        uk: 'Підтвердити',
        en: 'Confirm',
        ru: 'Подтвердить',
      );
  String get smartisRejectCta => _t(
        uk: 'Відхилити',
        en: 'Reject',
        ru: 'Отклонить',
      );
  String get smartisIntentLabel => _t(uk: 'Дія', en: 'Intent', ru: 'Действие');
  String get smartisSummaryLabel => _t(uk: 'Опис змін', en: 'Dry-run preview', ru: 'Описание изменений');
  String get smartisExpiresLabel => _t(uk: 'Діє до', en: 'Expires at', ru: 'Действует до');
  String get smartisSourceLabel => _t(uk: 'Джерело', en: 'Source', ru: 'Источник');
  String get smartisSourceLlm => _t(uk: 'Локальний AI (Host)', en: 'Local AI (Host)', ru: 'Локальный AI (Host)');
  String get smartisSourceOffline => _t(uk: 'Офлайн-парсер', en: 'Offline Parser', ru: 'Офлайн-парсер');
  String get smartisRecentProposalsTitle => _t(
        uk: 'Історія пропозицій',
        en: 'Recent Proposals',
        ru: 'История предложений',
      );
  String get smartisNoProposalsYet => _t(
        uk: 'Введіть команду або оберіть підказку, щоб отримати безпечний попередній перегляд.',
        en: 'Enter a command or tap a chip to generate a safe preview before applying.',
        ru: 'Введите команду или выберите подсказку для безопасного предпросмотра.',
      );
  String get smartisProposalConfirmedSnack => _t(
        uk: 'Пропозицію підтверджено та застосовано',
        en: 'Proposal confirmed and applied',
        ru: 'Предложение подтверждено и применено',
      );
  String get smartisProposalRejectedSnack => _t(
        uk: 'Пропозицію відхилено',
        en: 'Proposal rejected',
        ru: 'Предложение отклонено',
      );
  String get smartisDraftNeedsClarification => _t(
        uk: 'Потрібне уточнення параметрів команди',
        en: 'Command needs clarification before applying',
        ru: 'Требуется уточнение параметров команды',
      );

  String smartisProposalStatusName(String status) {
    return switch (status) {
      'proposed' => _t(uk: 'Очікує підтвердження', en: 'Pending confirmation', ru: 'Ожидает подтверждения'),
      'accepted' => _t(uk: 'Підтверджено', en: 'Accepted', ru: 'Подтверждено'),
      'executed' => _t(uk: 'Виконано', en: 'Executed', ru: 'Выполнено'),
      'rejected' => _t(uk: 'Відхилено', en: 'Rejected', ru: 'Отклонено'),
      'failed' => _t(uk: 'Помилка виконання', en: 'Failed', ru: 'Ошибка выполнения'),
      'expired' => _t(uk: 'Прострочено', en: 'Expired', ru: 'Истекло'),
      _ => status,
    };
  }

  String smartisIntentName(String wireName) {
    return switch (wireName) {
      'create_node' => _t(uk: 'Створити локацію', en: 'Create location', ru: 'Создать локацию'),
      'create_item_type' => _t(uk: 'Створити тип товару', en: 'Create item type', ru: 'Создать тип товара'),
      'create_item' => _t(uk: 'Створити обʼєкт', en: 'Create item', ru: 'Создать объект'),
      'place_item' => _t(uk: 'Розмістити товар', en: 'Place item', ru: 'Разместить товар'),
      'move_item' => _t(uk: 'Перемістити товар', en: 'Move item', ru: 'Переместить товар'),
      'receive_item' => _t(uk: 'Приймання товару', en: 'Receive stock', ru: 'Приёмка товара'),
      'consume_item' => _t(uk: 'Списання товару', en: 'Consume stock', ru: 'Списание товара'),
      'count_item' => _t(uk: 'Інвентаризація', en: 'Stock count', ru: 'Инвентаризация'),
      'reserve_item' => _t(uk: 'Резервування', en: 'Reserve stock', ru: 'Резервирование'),
      'release_reservation' => _t(uk: 'Зняти резерв', en: 'Release reservation', ru: 'Снять резерв'),
      'fulfill_reservation' => _t(uk: 'Відвантажити резерв', en: 'Fulfill reservation', ru: 'Отгрузить резерв'),
      'assign_code' => _t(uk: 'Привʼязати код', en: 'Assign code', ru: 'Привязать код'),
      'revoke_code' => _t(uk: 'Відкликати код', en: 'Revoke code', ru: 'Отозвать код'),
      'create_task' => _t(uk: 'Створити задачу', en: 'Create task', ru: 'Создать задачу'),
      'soft_delete_entity' => _t(uk: 'Видалити у смітник', en: 'Move to trash', ru: 'Удалить в корзину'),
      _ => _t(uk: 'Нерозпізнана команда', en: 'Unsupported command', ru: 'Нераспознанная команда'),
    };
  }

  // Signals Inbox
  String get smartisRunAdvisorCta => _t(
        uk: 'Запустити радник',
        en: 'Run Advisor',
        ru: 'Запустить советник',
      );
  String get smartisSignalsEmpty => _t(
        uk: 'Активних сигналів немає — склад у порядку.',
        en: 'No active signals — inventory is healthy.',
        ru: 'Активных сигналов нет — склад в порядке.',
      );
  String get smartisResolveSignalCta => _t(
        uk: 'Вирішити',
        en: 'Resolve',
        ru: 'Решить',
      );
  String get smartisDismissSignalCta => _t(
        uk: 'Відхилити',
        en: 'Dismiss',
        ru: 'Отклонить',
      );
  String get smartisAcceptSignalProposalCta => _t(
        uk: 'Створити пропозицію',
        en: 'Accept Proposal',
        ru: 'Создать предложение',
      );
  String get smartisSignalResolvedSnack => _t(
        uk: 'Сигнал позначено як вирішений',
        en: 'Signal resolved',
        ru: 'Сигнал отмечен как решённый',
      );
  String get smartisSignalDismissedSnack => _t(
        uk: 'Сигнал відхилено',
        en: 'Signal dismissed',
        ru: 'Сигнал отклонён',
      );
  String get smartisAdvisorDoneSnack => _t(
        uk: 'Перевірку радника завершено',
        en: 'Advisor scan complete',
        ru: 'Проверка советника завершена',
      );
  String get smartisFilterActive => _t(uk: 'Активні', en: 'Active', ru: 'Активные');

  String smartisSeverityName(String severity) {
    return switch (severity) {
      'critical' => _t(uk: 'Критичний', en: 'Critical', ru: 'Критический'),
      'warning' => _t(uk: 'Попередження', en: 'Warning', ru: 'Предупреждение'),
      _ => _t(uk: 'Інфо', en: 'Info', ru: 'Инфо'),
    };
  }

  String smartisSignalKindName(String kind) {
    return switch (kind) {
      'reorderStock' => _t(uk: 'Низький залишок', en: 'Low stock', ru: 'Низкий остаток'),
      'reviewCapacity' => _t(uk: 'Місткість локації', en: 'Capacity limit', ru: 'Вместимость локации'),
      'moveItem' => _t(uk: 'Сумісність / Переміщення', en: 'Compatibility / Move', ru: 'Совместимость / Перемещение'),
      'reviewRule' => _t(uk: 'Правило / Конфлікт', en: 'Rule / Discrepancy', ru: 'Правило / Расхождение'),
      'observeDevice' => _t(uk: 'Термін придатності / Стан', en: 'Expiry / Device check', ru: 'Срок годности / Проверка'),
      _ => kind,
    };
  }

  // =========================================================================
  // Phase 4: Mobile POS Commerce, SoftPOS / Split Payment, PRRO & Enterprise
  // =========================================================================

  String get navEnterprise => _t(uk: 'Охорона / ERP', en: 'Enterprise', ru: 'Enterprise');

  // Shift Bar & Z-Report
  String get posShiftOpeningCash => _t(
        uk: 'Початкова готівка в касі',
        en: 'Opening cash float',
        ru: 'Начальная наличность в кассе',
      );
  String get posShiftClosingCash => _t(
        uk: 'Фактична готівка при закритті',
        en: 'Counted cash in drawer',
        ru: 'Фактическая наличность при закрытии',
      );
  String get posShiftExpectedCash => _t(
        uk: 'Очікувана готівка',
        en: 'Expected cash',
        ru: 'Ожидаемая наличность',
      );
  String get posShiftVariance => _t(
        uk: 'Різниця каси',
        en: 'Cash variance',
        ru: 'Расхождение кассы',
      );
  String get posShiftSalesCount => _t(uk: 'Продажів', en: 'Sales', ru: 'Продаж');
  String get posShiftRefundsCount => _t(uk: 'Повернень', en: 'Refunds', ru: 'Возвратов');
  String get posShiftGrossTotal => _t(uk: 'Виторг', en: 'Gross sales', ru: 'Выручка');
  String get posShiftNetTotal => _t(uk: 'Чистий підсумок', en: 'Net total', ru: 'Чистый итог');
  String get posZReportTitle => _t(
        uk: 'Z-звіт закритої зміни',
        en: 'Shift Z-Report',
        ru: 'Z-отчёт закрытой смены',
      );
  String get posShiftNotes => _t(uk: 'Примітка до зміни', en: 'Shift notes', ru: 'Примечание к смене');
  String get posSelectStoreNode => _t(
        uk: 'Магазин / склад',
        en: 'Store / warehouse',
        ru: 'Магазин / склад',
      );

  // Cart, Discounts & Supervisor Override
  String get posCartTitle => _t(uk: 'Поточний чек', en: 'Active Cart', ru: 'Текущий чек');
  String get posCatalogQuickAdd => _t(uk: 'Швидкий каталог', en: 'Quick Catalog', ru: 'Быстрый каталог');
  String get posSubtotal => _t(uk: 'Проміжний підсумок', en: 'Subtotal', ru: 'Подытог');
  String get posDiscount => _t(uk: 'Знижка', en: 'Discount', ru: 'Скидка');
  String get posDiscountPercent => _t(uk: 'Знижка (%)', en: 'Discount (%)', ru: 'Скидка (%)');
  String get posTaxVat => _t(uk: 'ПДВ / Податок', en: 'VAT / Tax', ru: 'НДС / Налог');
  String get posGrandTotal => _t(uk: 'До сплати', en: 'Total Due', ru: 'К оплате');
  String get posClearCart => _t(uk: 'Очистити чек', en: 'Clear Cart', ru: 'Очистить чек');
  String posCashierLimitHint(int maxPct) => _t(
        uk: 'Ліміт касира: до $maxPct%',
        en: 'Cashier limit: up to $maxPct%',
        ru: 'Лимит кассира: до $maxPct%',
      );
  String get posDiscountLimitExceeded => _t(
        uk: 'Перевищено ліміт знижки касира — потрібне підтвердження супервайзера',
        en: 'Cashier discount limit exceeded — supervisor override required',
        ru: 'Превышен лимит скидки кассира — требуется подтверждение супервайзера',
      );
  String get posSupervisorOverrideTitle => _t(
        uk: 'Підтвердження супервайзера',
        en: 'Supervisor Override',
        ru: 'Подтверждение супервайзера',
      );
  String get posSupervisorOverrideHint => _t(
        uk: 'Оберіть супервайзера та вкажіть причину для надання знижки понад ліміт касира.',
        en: 'Select an authorized supervisor and enter a reason to approve this discount.',
        ru: 'Выберите авторизованного супервайзера и укажите причину для одобрения скидки.',
      );
  String get posSupervisorLabel => _t(uk: 'Супервайзер', en: 'Supervisor', ru: 'Супервайзер');
  String get posOverrideReasonLabel => _t(uk: 'Причина', en: 'Reason', ru: 'Причина');
  String get posOverrideApproveCta => _t(
        uk: 'Схвалити знижку',
        en: 'Approve Discount',
        ru: 'Одобрить скидку',
      );
  String get posOverrideApprovedBadge => _t(
        uk: 'Схвалено супервайзером',
        en: 'Supervisor Approved',
        ru: 'Одобрено супервайзером',
      );

  // 2-Tap Payment Sheet
  String get posPayNowCta => _t(uk: 'Оплатити', en: 'Pay Now', ru: 'Оплатить');
  String get posPaymentSheetTitle => _t(
        uk: 'Оплата чеку (2 дотики)',
        en: '2-Tap Checkout Payment',
        ru: 'Оплата чека (2 касания)',
      );
  String get posMethodSoftPos => 'NFC Tap-to-Pay (SoftPOS)';
  String get posMethodQr => _t(uk: 'QR-оплата', en: 'QR Payment', ru: 'QR-оплата');
  String get posMethodCash => _t(uk: 'Готівка', en: 'Cash', ru: 'Наличные');
  String get posMethodSplit => _t(uk: 'Змішана оплата', en: 'Split Tender', ru: 'Смешанная оплата');
  String get posCashTendered => _t(uk: 'Отримано готівкою', en: 'Cash tendered', ru: 'Получено наличными');
  String get posCashChange => _t(uk: 'Решта', en: 'Change due', ru: 'Сдача');
  String get posSplitFirstLeg => _t(uk: 'Частина 1 (Готівка)', en: 'Leg 1 (Cash)', ru: 'Часть 1 (Наличные)');
  String get posSplitSecondLeg => _t(uk: 'Частина 2 (SoftPOS / QR)', en: 'Leg 2 (SoftPOS / QR)', ru: 'Часть 2 (SoftPOS / QR)');
  String get posSplitRemaining => _t(uk: 'Залишок до сплати', en: 'Remaining', ru: 'Остаток к оплате');
  String get posConfirmPaymentCta => _t(
        uk: 'Підтвердити оплату',
        en: 'Confirm Payment',
        ru: 'Подтвердить оплату',
      );
  String get posPaymentUnderpaid => _t(
        uk: 'Сума оплати менша за підсумок чеку',
        en: 'Tendered amount is less than total due',
        ru: 'Сумма оплаты меньше итога чека',
      );

  // e-Receipt (PRRO) & Thermal Printing (ESC/POS + ZPL)
  String get posEReceiptTitle => _t(
        uk: 'Електронний чек (ПРРО)',
        en: 'Fiscal e-Receipt (PRRO)',
        ru: 'Электронный чек (ПРРО)',
      );
  String get posFiscalNumber => _t(uk: 'Фіскальний номер', en: 'Fiscal number', ru: 'Фискальный номер');
  String get posFiscalOnline => _t(
        uk: 'Фіскалізовано онлайн',
        en: 'Fiscalized Online',
        ru: 'Фискализировано онлайн',
      );
  String get posFiscalOfflineQueued => _t(
        uk: 'Офлайн-черга ПРРО (очікує відправки)',
        en: 'Offline PRRO Queue (pending sync)',
        ru: 'Офлайн-очередь ПРРО (ожидает отправки)',
      );
  String get posPrintReceiptCta => _t(
        uk: 'Друк чеку (ESC/POS)',
        en: 'Print Receipt (ESC/POS)',
        ru: 'Печать чека (ESC/POS)',
      );
  String get posPrintLabelCta => _t(
        uk: 'Друк цінника (ZPL)',
        en: 'Print Shelf Label (ZPL)',
        ru: 'Печать ценника (ZPL)',
      );
  String posPrintSuccess(int byteCount) => _t(
        uk: 'Надіслано на термопринтер ($byteCount байт)',
        en: 'Sent to thermal printer ($byteCount bytes)',
        ru: 'Отправлено на термопринтер ($byteCount байт)',
      );
  String posPendingFiscalQueue(int count) => _t(
        uk: 'У черзі ПРРО: $count',
        en: 'PRRO offline queue: $count',
        ru: 'В очереди ПРРО: $count',
      );
  String get posFlushFiscalQueueCta => _t(uk: 'Синхр. ПРРО', en: 'Flush PRRO', ru: 'Синхр. ПРРО');

  // Returns / Refunds
  String get posRefundCta => _t(uk: 'Повернення', en: 'Refund', ru: 'Возврат');
  String get posRefundSheetTitle => _t(
        uk: 'Повернення товару',
        en: 'Return & Refund',
        ru: 'Возврат товара',
      );
  String get posRefundQty => _t(uk: 'Кількість до повернення', en: 'Refund quantity', ru: 'Кол-во к возврату');
  String get posRefundDisposition => _t(uk: 'Стан товару', en: 'Return disposition', ru: 'Состояние товара');
  String get posDispositionRestock => _t(uk: 'На полицю', en: 'Restock', ru: 'На полку');
  String get posDispositionDefect => _t(uk: 'Брак', en: 'Defect', ru: 'Брак');
  String get posDispositionWriteOff => _t(uk: 'Утиль', en: 'Write-off', ru: 'Утиль');
  String get posRefundReason => _t(uk: 'Причина повернення', en: 'Refund reason', ru: 'Причина возврата');
  String get posRefundConfirmCta => _t(
        uk: 'Оформити повернення',
        en: 'Process Refund',
        ru: 'Оформить возврат',
      );
  String get posReturnReceiptTitle => _t(
        uk: 'Чек повернення',
        en: 'Return Receipt',
        ru: 'Чек возврата',
      );
  String get posRefundedBadge => _t(uk: 'Повернено', en: 'Refunded', ru: 'Возвращено');
  String get posSalesHistoryTitle => _t(
        uk: 'Завершені продажі',
        en: 'Completed Sales',
        ru: 'Завершённые продажи',
      );

  // Enterprise Perimeter, Audit Export & ERP CSV
  String get enterprisePerimeterTitle => _t(
        uk: 'Периметр доступу (Wi-Fi та GPS)',
        en: 'Access Perimeter (Wi-Fi & GPS)',
        ru: 'Периметр доступа (Wi-Fi и GPS)',
      );
  String get enterprisePerimeterAllowed => _t(
        uk: 'У периметрі магазину (дозволено)',
        en: 'Inside Store Perimeter (Allowed)',
        ru: 'В периметре магазина (разрешено)',
      );
  String get enterprisePerimeterBlocked => _t(
        uk: 'Поза периметром — касу заблоковано',
        en: 'Outside Perimeter — POS Blocked',
        ru: 'Вне периметра — касса заблокирована',
      );
  String get enterpriseWifiSsidLabel => _t(
        uk: 'Поточний Wi-Fi SSID',
        en: 'Current Wi-Fi SSID',
        ru: 'Текущий Wi-Fi SSID',
      );
  String get enterpriseAllowedSsidsLabel => _t(
        uk: 'Дозволені Wi-Fi SSID (через кому)',
        en: 'Allowed Wi-Fi SSIDs (comma-separated)',
        ru: 'Разрешённые Wi-Fi SSID (через запятую)',
      );
  String get enterpriseGraceMinutesLabel => _t(
        uk: 'Грейс-період Wi-Fi (хв)',
        en: 'Wi-Fi grace period (min)',
        ru: 'Грейс-период Wi-Fi (мин)',
      );
  String get enterpriseGpsCoordsLabel => _t(
        uk: 'Поточні GPS координати (lat, lon)',
        en: 'Current GPS coordinates (lat, lon)',
        ru: 'Текущие GPS координаты (lat, lon)',
      );
  String get enterpriseGeofenceRadiusLabel => _t(
        uk: 'Радіус геозони (м)',
        en: 'Geofence radius (m)',
        ru: 'Радиус геозоны (м)',
      );
  String get enterpriseEnforcePerimeterLabel => _t(
        uk: 'Контролювати периметр під час продажу',
        en: 'Enforce perimeter during POS checkout',
        ru: 'Контролировать периметр при продаже',
      );
  String get enterpriseSavePerimeterCta => _t(
        uk: 'Зберегти периметр',
        en: 'Save Perimeter',
        ru: 'Сохранить периметр',
      );
  String get enterpriseSimulateOutsideCta => _t(
        uk: 'Поза периметром',
        en: 'Simulate Outside',
        ru: 'Вне периметра',
      );
  String get enterpriseSimulateInsideCta => _t(
        uk: 'У магазині',
        en: 'Simulate In-Store',
        ru: 'В магазине',
      );
  String get enterpriseAuditExportTitle => _t(
        uk: 'Незмінний аудит-експорт (SHA-256)',
        en: 'Tamper-Evident Audit Export (SHA-256)',
        ru: 'Неизменяемый аудит-экспорт (SHA-256)',
      );
  String get enterpriseAuditExportCta => _t(
        uk: 'Експортувати аудит',
        en: 'Export Audit',
        ru: 'Экспортировать аудит',
      );
  String get enterpriseAuditVerifyCta => _t(
        uk: 'Перевірити цілісність',
        en: 'Verify Export',
        ru: 'Проверить целостность',
      );
  String get enterpriseAuditVerifiedOk => _t(
        uk: 'Підпис та хеш-ланцюг аудиту підтверджено (OK)',
        en: 'Audit export signature & hash chain verified (OK)',
        ru: 'Подпись и хеш-цепочка аудита подтверждены (OK)',
      );
  String get enterpriseAuditTampered => _t(
        uk: 'ВИЯВЛЕНО ПІДМІНУ АУДИТ-ЕКСПОРТУ',
        en: 'AUDIT EXPORT TAMPERING DETECTED',
        ru: 'ОБНАРУЖЕНА ПОДМЕНА АУДИТ-ЭКСПОРТА',
      );
  String get enterpriseErpCsvTitle => _t(
        uk: 'Інтеграція ERP (CSV імпорт/експорт)',
        en: 'ERP CSV Connector (Import / Export)',
        ru: 'Интеграция ERP (CSV импорт/экспорт)',
      );
  String get enterpriseErpExportCta => _t(
        uk: 'Експорт залишків CSV',
        en: 'Export Stock CSV',
        ru: 'Экспорт остатков CSV',
      );
  String get enterpriseErpImportCta => _t(
        uk: 'Імпорт залишків CSV',
        en: 'Import Stock CSV',
        ru: 'Импорт остатков CSV',
      );
  String get enterpriseErpCsvPlaceholder => _t(
        uk: 'CSV дані для обміну з ERP...',
        en: 'CSV payload for ERP exchange...',
        ru: 'CSV данные для обмена с ERP...',
      );
  String enterpriseErpImportSuccess(int count) => _t(
        uk: 'Імпортовано позицій з CSV: $count',
        en: 'Imported CSV rows: $count',
        ru: 'Импортировано позиций из CSV: $count',
      );
}