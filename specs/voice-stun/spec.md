# Звонки через STUN на Keenetic

## Требования и критерии
При включённой категории голосовых звонков принимать UDP 596–599 и 1024–65535. Обрабатывать только исходящие STUN и Discord Discovery на старте. Сохранить UDP 443, пользовательские стратегии и отключение категории. Проверить соответствие исходникам обеих версий.

## План и задачи
- [x] T01 Сверить blitss 65cd67a1, bol-van/zapret 5fa754d0 (nfq/protocol.c, nfq/desync.c) и zapret2-z2k v1.0.9-z2k-r0 (nfq2/protocol.c, lua/zapret-antidpi.lua).
- [x] T02 Доставить образец, адаптировать отправку и генератор.
- [x] T03 Конфигурации и отключение проверяет test_category_config.sh, отправку и ошибки test_voice_stun.sh, выбор custom.d test_category_custom.sh. Публикацию проверяем по тегу и манифесту.
- [ ] T04 Проверить реальные звонки FaceTime, Telegram, Meet в затронутой сети.

Проверки IsStunMessage и IsDiscordIpDiscoveryRequest совпадают. В zapret1 DESYNC_FAKE при успехе вызывает udp_orig_send с bForceSend. В zapret2 fake не отправляет оригинал. Сохраняем окно старта и автоподбор Z2K. Версия и локальные настройки движка автора неизвестны.
