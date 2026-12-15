# shellcheck shell=bash
# Translation table: key|fa|en|zh|ru. Technical terms stay in English on purpose,
# so protocol and command names match what clients and documentation show.
SB233_LANG="${SB233_LANG:-en}"
declare -A SB233_MSG=()

sb233_load_lang() {
    SB233_LANG="$1"
    SB233_MSG=()
    local key fa en zh ru
    while IFS='|' read -r key fa en zh ru; do
        [[ -z "$key" || "$key" == \#* ]] && continue
        case "$SB233_LANG" in
        fa) SB233_MSG["$key"]="$fa" ;;
        zh) SB233_MSG["$key"]="$zh" ;;
        ru) SB233_MSG["$key"]="$ru" ;;
        *) SB233_MSG["$key"]="$en" ;;
        esac
    done <<'SB233_I18N'
welcome|به دنیای مدیریت sing-box خوش آمدید!|Welcome to the sing-box manager world!|欢迎来到 sing-box 管理脚本世界哒！|Добро пожаловать в мир управления sing-box!
author_repo|نویسنده: %s  ·  مخزن: %s|Author: %s  ·  Repository: %s|作者：%s  ·  仓库：%s|Автор: %s  ·  Репозиторий: %s
script_version|نسخه اسکریپت|Script version|脚本版本|Версия скрипта
core_version|نسخه هسته sing-box|sing-box core version|sing-box 核心版本|Версия ядра sing-box
core_channel|کانال هسته|Core channel|核心通道|Канал ядра
channel_stable|پایدار (stable)|Stable|正式版 (stable)|Стабильный (stable)
channel_beta|آزمایشی (beta)|Beta|测试版 (beta)|Тестовый (beta)
service_status|وضعیت سرویس|Service status|服务状态|Статус службы
running|در حال اجرا|running|运行中|работает
stopped|متوقف|stopped|已停止|остановлена
not_installed|نصب نشده|not installed|未安装|не установлено
menu_title|می‌توانید یکی از کارهای زیر را انتخاب کنید:|You can choose one of the following actions:|你可以选择以下操作哦：|Вы можете выбрать одно из следующих действий:
menu_add|افزودن پیکربندی|Add configuration|添加配置|Добавить конфигурацию
menu_change|تغییر پیکربندی|Change configuration|更改配置|Изменить конфигурацию
menu_view|مشاهده پیکربندی|View configuration|查看配置|Просмотреть конфигурацию
menu_delete|حذف پیکربندی|Delete configuration|删除配置|Удалить конфигурацию
menu_manage|مدیریت اجرا|Run management|运行管理|Управление службой
menu_update|به‌روزرسانی|Update|更新|Обновление
menu_uninstall|حذف نصب|Uninstall|卸载|Удалить
menu_help|راهنما|Help|帮助|Справка
menu_other|سایر|Other|其他|Прочее
menu_about|درباره|About|关于|О программе
prompt_choice|لطفاً یک گزینه انتخاب کنید (%s) (｡･ω･｡): |Please choose an option (%s) (｡･ω･｡): |请选择一个操作 (%s) (｡･ω･｡): |Выберите действие (%s) (｡･ω･｡): 
prompt_select|لطفاً انتخاب کنید (%s): |Please select (%s): |请选择 (%s): |Выберите (%s): 
invalid_option|گزینه نامعتبر است، لطفاً عددی بین %s وارد کنید|Invalid option, please enter a number in %s|无效的选项，请输入 %s 之间的数字哦~|Неверный вариант, введите число в диапазоне %s
select_protocol|لطفاً پروتکل را انتخاب کنید:|Please select a protocol:|请选择协议：|Выберите протокол:
select_config|لطفاً فایل پیکربندی را انتخاب کنید:|Please select a configuration file:|请选择配置文件：|Выберите файл конфигурации:
select_item|لطفاً مورد قابل تغییر را انتخاب کنید:|Please select an item to change:|请选择要更改的项：|Выберите изменяемый параметр:
no_config|هیچ پیکربندی‌ای وجود ندارد|No configuration exists yet|还没有任何配置|Конфигураций пока нет
config_not_found|پیکربندی یافت نشد: %s|Configuration not found: %s|找不到配置：%s|Конфигурация не найдена: %s
enter_port|پورت را وارد کنید (خالی = تصادفی): |Enter port (empty = random): |请输入端口（留空随机）: |Введите порт (пусто = случайный): 
enter_domain|دامنه را وارد کنید: |Enter domain: |请输入域名: |Введите домен: 
enter_password|رمز عبور را وارد کنید (خالی = خودکار): |Enter password (empty = auto): |请输入密码（留空自动生成）: |Введите пароль (пусто = авто): 
enter_username|نام کاربری را وارد کنید (خالی = 233boy): |Enter username (empty = 233boy): |请输入用户名（留空 233boy）: |Введите имя пользователя (пусто = 233boy): 
enter_path|مسیر را وارد کنید (خالی = خودکار): |Enter path (empty = auto): |请输入路径（留空自动生成）: |Введите путь (пусто = авто): 
enter_uuid|UUID را وارد کنید (خالی = خودکار): |Enter UUID (empty = auto): |请输入 UUID（留空自动生成）: |Введите UUID (пусто = авто): 
enter_target_addr|آدرس مقصد را وارد کنید: |Enter target address: |请输入目标地址: |Введите адрес назначения: 
enter_target_port|پورت مقصد را وارد کنید: |Enter target port: |请输入目标端口: |Введите порт назначения: 
enter_sni|SNI را وارد کنید (خالی = تصادفی): |Enter SNI (empty = random): |请输入 SNI（留空随机）: |Введите SNI (пусто = случайный): 
enter_new_value|مقدار جدید را وارد کنید (auto = خودکار): |Enter new value (auto = automatic): |请输入新值（auto = 自动生成）: |Введите новое значение (auto = автоматически): 
enter_web|آدرس وب‌سایت پوششی را وارد کنید (خالی = حذف): |Enter camouflage website (empty = remove): |请输入伪装网站（留空删除）: |Введите маскировочный сайт (пусто = удалить): 
confirm_delete|برای تأیید حذف Enter بزنید، یا هر چیز دیگری برای لغو: |Press Enter to confirm deletion, anything else to cancel: |回车确认删除，输入其他内容取消: |Нажмите Enter для подтверждения удаления, что-либо другое для отмены: 
deleted|حذف شد: %s|Deleted: %s|已删除：%s|Удалено: %s
changed|تغییر اعمال شد: %s|Change applied: %s|更改已生效：%s|Изменение применено: %s
added|پیکربندی افزوده شد: %s|Configuration added: %s|配置已添加：%s|Конфигурация добавлена: %s
start|شروع|Start|启动|Запустить
stop|توقف|Stop|停止|Остановить
restart|راه‌اندازی مجدد|Restart|重启|Перезапустить
doing|در حال انجام %s...|Working on %s...|正在%s，请稍候...|Выполняется: %s...
success|انجام شد|Done|完成啦~|Готово
failed|ناموفق بود|Failed|失败了|Не удалось
warning|هشدار|Warning|警告|Предупреждение
protocol|پروتکل|Protocol|协议|Протокол
address|آدرس|Address|地址|Адрес
port|پورت|Port|端口|Порт
password|رمز عبور|Password|密码|Пароль
username|نام کاربری|Username|用户名|Имя пользователя
method|روش رمزنگاری|Encryption method|加密方式|Метод шифрования
transport|انتقال|Transport|传输方式|Транспорт
host|دامنه (host)|Host|域名 (host)|Хост
path|مسیر (path)|Path|路径 (path)|Путь (path)
flow|Flow|Flow|Flow|Flow
public_key|کلید عمومی (public key)|Public key|公钥 (public key)|Публичный ключ (public key)
fingerprint|اثر انگشت گواهی (pinSHA256)|Certificate fingerprint (pinSHA256)|证书指纹 (pinSHA256)|Отпечаток сертификата (pinSHA256)
congestion|کنترل ازدحام|Congestion control|拥塞控制|Контроль перегрузки
share_link|لینک اشتراک‌گذاری|Share link|分享链接|Ссылка для импорта
allow_insecure_note|در کلاینت گزینه allowInsecure را فعال کنید|Enable allowInsecure in your client|请在客户端开启 allowInsecure|Включите allowInsecure в клиенте
service_stopped_warn|سرویس متوقف است، این گره اکنون کار نمی‌کند|The service is stopped, this node will not work now|服务已停止，该节点现在无法使用|Служба остановлена, узел сейчас не работает
err_root|لطفاً با کاربر root اجرا کنید|Please run as root|请使用 root 用户运行|Запустите от имени root
err_arch|معماری پشتیبانی نمی‌شود: %s|Unsupported architecture: %s|不支持的架构：%s|Неподдерживаемая архитектура: %s
err_pkgmgr|مدیر بسته پشتیبانی‌شده‌ای یافت نشد (apt-get/yum/zypper/apk)|No supported package manager found (apt-get/yum/zypper/apk)|找不到支持的包管理器 (apt-get/yum/zypper/apk)|Не найден поддерживаемый менеджер пакетов (apt-get/yum/zypper/apk)
err_init|systemd یا OpenRC یافت نشد|Neither systemd nor OpenRC was found|找不到 systemd 或 OpenRC|Не найдены ни systemd, ни OpenRC
err_already|قبلاً نصب شده است، برای نصب مجدد از reinstall استفاده کنید|Already installed, use reinstall to install again|已经安装过了，重新安装请用 reinstall|Уже установлено, для переустановки используйте reinstall
err_unknown_arg|آرگومان ناشناخته: %s|Unknown argument: %s|未知参数：%s|Неизвестный аргумент: %s
err_invalid_port|پورت نامعتبر است: %s (۱ تا ۶۵۵۳۵)|Invalid port: %s (1-65535)|端口无效：%s（1-65535）|Неверный порт: %s (1-65535)
err_port_in_use|پورت در حال استفاده است: %s|Port is already in use: %s|端口已被占用：%s|Порт уже занят: %s
err_invalid_uuid|UUID نامعتبر است: %s|Invalid UUID: %s|UUID 无效：%s|Неверный UUID: %s
err_invalid_path|مسیر باید به شکل /xxx باشد: %s|Path must look like /xxx: %s|路径必须是 /xxx 形式：%s|Путь должен быть вида /xxx: %s
err_invalid_method|روش رمزنگاری نامعتبر است: %s|Invalid encryption method: %s|加密方式无效：%s|Неверный метод шифрования: %s
err_domain_required|دامنه الزامی است|Domain is required|域名必填|Домен обязателен
err_invalid_domain|دامنه نامعتبر است: %s|Invalid domain: %s|域名无效：%s|Неверный домен: %s
err_dns_mismatch|دامنه %s به IP این سرور (%s) اشاره نمی‌کند|Domain %s does not resolve to this server IP (%s)|域名 %s 未解析到本机 IP（%s）|Домен %s не указывает на IP этого сервера (%s)
dns_hint|رکورد A/AAAA را به IP سرور اشاره دهید؛ در Cloudflare پروکسی را خاموش کنید (DNS only)، سپس Enter بزنید|Point the A/AAAA record to the server IP; on Cloudflare disable the proxy (DNS only), then press Enter|请将 A/AAAA 记录解析到服务器 IP，Cloudflare 须关闭代理 (DNS only)，然后回车|Направьте запись A/AAAA на IP сервера; в Cloudflare отключите прокси (DNS only), затем нажмите Enter
err_anytls_version|AnyTLS به هسته sing-box نسخه 1.12.0 یا بالاتر نیاز دارد (فعلی: %s)|AnyTLS requires sing-box core 1.12.0 or newer (current: %s)|AnyTLS 需要 sing-box 核心 1.12.0 或更高（当前：%s）|AnyTLS требует ядро sing-box 1.12.0 или новее (текущее: %s)
err_change_unsupported|این مورد برای این پروتکل قابل تغییر نیست: %s|This item cannot be changed for this protocol: %s|该协议不支持更改此项：%s|Этот параметр нельзя изменить для данного протокола: %s
err_no_link|برای Direct لینک اشتراک‌گذاری وجود ندارد|Direct has no share link|Direct 没有分享链接|У Direct нет ссылки для импорта
err_download|دانلود ناموفق بود: %s|Download failed: %s|下载失败：%s|Не удалось скачать: %s
err_core_missing|هسته sing-box یافت نشد، ابتدا نصب کنید|sing-box core not found, please install first|找不到 sing-box 核心，请先安装|Ядро sing-box не найдено, сначала установите его
err_empty|مقدار نمی‌تواند خالی باشد|Value must not be empty|不能为空|Значение не должно быть пустым
err_unknown_protocol|پروتکل ناشناخته: %s|Unknown protocol: %s|未知协议：%s|Неизвестный протокол: %s
choose_language|لطفاً زبان را انتخاب کنید / Please choose a language:|Please choose a language / لطفاً زبان را انتخاب کنید:|请选择语言 / Please choose a language:|Выберите язык / Please choose a language:
lang_saved|زبان تنظیم شد: %s|Language set to: %s|语言已设置为：%s|Язык установлен: %s
switch_language|تغییر زبان|Switch language|切换语言|Сменить язык
cert_settings|تنظیمات گواهی (خودامضا / دامنه)|Certificate settings (self-signed / domain)|证书设置（自签 / 域名证书）|Настройки сертификата (самоподписанный / доменный)
cert_choose|این گره به گواهی TLS نیاز دارد، نوع گواهی را انتخاب کنید (فقط بار اول پرسیده می‌شود):|This node needs a TLS certificate, choose the certificate type (asked only the first time):|该节点需要 TLS 证书，请选择证书类型（仅首次询问）：|Этому узлу нужен TLS-сертификат, выберите тип (спрашивается только в первый раз):
cert_self|گواهی خودامضا (پیش‌فرض، کلاینت allowInsecure می‌خواهد)|Self-signed certificate (default, client needs allowInsecure)|自签证书（默认，客户端需开 allowInsecure）|Самоподписанный сертификат (по умолчанию, клиенту нужен allowInsecure)
cert_domain|گواهی دامنه ACME (دامنه لازم است، تمدید خودکار)|Domain certificate via ACME (domain required, auto-renewal)|域名证书 ACME（需域名，自动续期）|Доменный сертификат ACME (нужен домен, автопродление)
cert_current|گواهی فعلی|Current certificate|当前证书|Текущий сертификат
cert_domain_saved|گواهی دامنه ذخیره شد: %s (گره‌های بعدی خودکار از آن استفاده می‌کنند)|Domain certificate saved: %s (later nodes reuse it automatically)|域名证书已保存：%s（后续节点自动复用）|Доменный сертификат сохранён: %s (следующие узлы используют его автоматически)
cert_switched_self|به گواهی خودامضا برگشتید؛ گره‌های TLS مستقیم بازنویسی شدند|Switched back to the self-signed certificate; direct TLS nodes were rewritten|已切换回自签证书，直连 TLS 节点已重写|Возврат к самоподписанному сертификату; прямые TLS-узлы переписаны
cert_applied|حالت گواهی روی گره‌های TLS مستقیم اعمال شد|Certificate mode applied to direct TLS nodes|证书模式已应用到直连 TLS 节点|Режим сертификата применён к прямым TLS-узлам
caddy_installing|در حال نصب Caddy برای TLS خودکار...|Installing Caddy for automatic TLS...|正在安装 Caddy 以启用自动 TLS...|Установка Caddy для автоматического TLS...
caddy_ports_warn|پورت 80 یا 443 اشغال است، Caddy روی پورت‌های %s/%s کار خواهد کرد؛ Enter بزنید|Port 80 or 443 is busy, Caddy will use ports %s/%s; press Enter|80 或 443 端口被占用，Caddy 将使用 %s/%s 端口；回车继续|Порт 80 или 443 занят, Caddy будет использовать порты %s/%s; нажмите Enter
update_core|به‌روزرسانی هسته sing-box|Update sing-box core|更新 sing-box 核心|Обновить ядро sing-box
update_script|به‌روزرسانی اسکریپت|Update script|更新脚本|Обновить скрипт
update_caddy|به‌روزرسانی Caddy|Update Caddy|更新 Caddy|Обновить Caddy
choose_channel|کانال هسته را انتخاب کنید:|Choose the core channel:|请选择核心通道：|Выберите канал ядра:
updating|در حال به‌روزرسانی %s به %s...|Updating %s to %s...|正在将 %s 更新到 %s...|Обновление %s до %s...
already_latest|از قبل آخرین نسخه است: %s|Already the latest version: %s|已经是最新版本：%s|Уже последняя версия: %s
uninstall_confirm|برای حذف نصب y وارد کنید:|Type y to uninstall:|输入 y 确认卸载: |Введите y для удаления: 
uninstall_caddy_q|Caddy هم حذف شود؟ (y = بله، خالی = فقط sing-box): |Also remove Caddy? (y = yes, empty = sing-box only): |同时卸载 Caddy 吗？(y = 是，留空 = 只卸 sing-box): |Удалить также Caddy? (y = да, пусто = только sing-box): 
uninstalled|حذف نصب انجام شد|Uninstalled|已卸载|Удалено
cancelled|لغو شد|Cancelled|已取消|Отменено
bbr_enable|فعال‌سازی BBR|Enable BBR|启用 BBR|Включить BBR
bbr_enabled|BBR فعال شد (tcp_congestion_control=bbr, default_qdisc=fq)|BBR enabled (tcp_congestion_control=bbr, default_qdisc=fq)|BBR 已启用 (tcp_congestion_control=bbr, default_qdisc=fq)|BBR включён (tcp_congestion_control=bbr, default_qdisc=fq)
bbr_kernel_old|هسته لینوکس خیلی قدیمی است (به 4.9 یا بالاتر نیاز است): %s|Linux kernel is too old (4.9 or newer required): %s|Linux 内核太旧（需要 4.9 或更高）：%s|Ядро Linux слишком старое (нужно 4.9 или новее): %s
view_log|مشاهده لاگ|View log|查看日志|Просмотр журнала
test_run|تست اجرا|Test run|测试运行|Тестовый запуск
reinstall|نصب مجدد اسکریپت|Reinstall script|重装脚本|Переустановить скрипт
set_dns|تنظیم DNS|Set DNS|设置 DNS|Настроить DNS
dns_set|DNS تنظیم شد: %s|DNS set to: %s|DNS 已设置为：%s|DNS установлен: %s
dns_cleared|DNS پاک شد|DNS cleared|DNS 已清除|DNS очищен
dns_choose|سرور DNS را انتخاب کنید:|Choose a DNS server:|请选择 DNS 服务器：|Выберите DNS-сервер:
log_level_set|سطح لاگ تنظیم شد: %s|Log level set to: %s|日志级别已设置为：%s|Уровень журнала установлен: %s
log_disabled|لاگ غیرفعال و فایل لاگ حذف شد|Logging disabled and log file removed|日志已禁用并删除日志文件|Журнал отключён и файл журнала удалён
import_none|پیکربندی قابل وارد کردنی از xray/v2ray یافت نشد|No importable xray/v2ray configuration found|没有可导入的 xray/v2ray 配置|Не найдено импортируемых конфигураций xray/v2ray
import_done|وارد کردن انجام شد: %s پیکربندی|Import finished: %s configuration(s)|导入完成：%s 个配置|Импорт завершён: конфигураций: %s
fix_done|تعمیر انجام شد: %s|Fix finished: %s|修复完成：%s|Исправление завершено: %s
empty_conf_warn|پوشه پیکربندی اکنون خالی است|The configuration directory is now empty|配置目录现在已空|Каталог конфигураций теперь пуст
qr_missing|qrencode نصب نیست، نصب کنید: %s|qrencode is not installed, install it with: %s|未安装 qrencode，请安装：%s|qrencode не установлен, установите: %s
debug_warn|این خروجی شامل اطلاعات حساس است، هنگام اشتراک‌گذاری آن را پاک کنید|This output contains secrets, redact it before sharing|此输出包含敏感信息，分享前请脱敏|Этот вывод содержит секреты, удалите их перед публикацией
ch_new|تغییر پروتکل|Change protocol|换协议|Сменить протокол
ch_port|تغییر پورت|Change port|改端口|Сменить порт
ch_passwd|تغییر رمز عبور|Change password|改密码|Сменить пароль
ch_id|تغییر UUID|Change UUID|改 UUID|Сменить UUID
ch_host|تغییر دامنه|Change domain|改域名|Сменить домен
ch_path|تغییر مسیر|Change path|改路径|Сменить путь
ch_web|تغییر وب‌سایت پوششی|Change camouflage website|改伪装网站|Сменить маскировочный сайт
ch_method|تغییر روش رمزنگاری|Change encryption method|改加密方式|Сменить метод шифрования
ch_key|تغییر کلید Reality|Change Reality key|改 Reality 密钥|Сменить ключ Reality
ch_sni|تغییر SNI|Change SNI|改 SNI|Сменить SNI
ch_full|تغییر کامل (همه پارامترها)|Full change (all parameters)|完整更改（全部参数）|Полное изменение (все параметры)
usage_add|کاربرد: sing-box add [protocol] [args...]  (auto = خودکار)|Usage: sing-box add [protocol] [args...]  (auto = automatic)|用法: sing-box add [protocol] [args...]（auto = 自动生成）|Использование: sing-box add [protocol] [args...]  (auto = автоматически)
help_title|راهنمای دستورها (sing-box یا sb):|Command help (sing-box or sb):|命令帮助（sing-box 或 sb）：|Справка по командам (sing-box или sb):
help_basic|بدون آرگومان: منوی اصلی؛ v/version نسخه؛ ip آی‌پی عمومی؛ pbk کلید Reality؛ get-port پورت تصادفی؛ ss2022 رمز Shadowsocks 2022|No argument: main menu; v/version; ip public IP; pbk Reality keypair; get-port random port; ss2022 Shadowsocks 2022 password|无参数：主菜单；v/version 版本；ip 公网 IP；pbk Reality 密钥对；get-port 随机端口；ss2022 生成 SS2022 密码|Без аргументов: главное меню; v/version; ip публичный IP; pbk ключи Reality; get-port случайный порт; ss2022 пароль Shadowsocks 2022
help_nodes|a/add افزودن؛ c/change تغییر؛ d/del حذف؛ dd/ddel حذف گروهی؛ i/info مشاهده؛ url لینک؛ qr کد QR؛ نام پیکربندی تطبیق تقریبی دارد|a/add; c/change; d/del; dd/ddel batch delete; i/info; url share link; qr QR code; config names match fuzzily|a/add 添加；c/change 更改；d/del 删除；dd/ddel 批量删；i/info 查看；url 分享链接；qr 二维码；配置名支持模糊匹配|a/add; c/change; d/del; dd/ddel групповое удаление; i/info; url ссылка; qr QR-код; имена конфигураций ищутся нечётко
help_change|موارد تغییر را می‌توان مستقیم نوشت: full/id/host/port/path/passwd/key/method/sni/new/web [name] [...]|Change items work as commands too: full/id/host/port/path/passwd/key/method/sni/new/web [name] [...]|更改项也可直接作命令：full/id/host/port/path/passwd/key/method/sni/new/web [name] [...]|Параметры изменения работают и как команды: full/id/host/port/path/passwd/key/method/sni/new/web [name] [...]
help_manage|start/stop/restart [caddy]؛ s/status؛ t/test؛ log [level]؛ dns [...]؛ bbr|start/stop/restart [caddy]; s/status; t/test; log [level]; dns [...]; bbr|start/stop/restart [caddy]；s/status；t/test；log [level]；dns [...]；bbr|start/stop/restart [caddy]; s/status; t/test; log [level]; dns [...]; bbr
help_update|u/update [core/sh/caddy] [version/stable/beta]؛ U/update.sh؛ un/uninstall؛ reinstall|u/update [core/sh/caddy] [version/stable/beta]; U/update.sh; un/uninstall; reinstall|u/update [core/sh/caddy] [version/stable/beta]；U/update.sh；un/uninstall；reinstall|u/update [core/sh/caddy] [version/stable/beta]; U/update.sh; un/uninstall; reinstall
help_extra|cert [self/domain <domain>/status] گواهی؛ lang [fa/en/zh/ru] زبان؛ fix/fix-all/fix-caddyfile/fix-config.json؛ in/import وارد کردن xray/v2ray؛ gen فقط JSON؛ no-auto-tls بدون Caddy؛ debug؛ bin دستور هسته|cert [self/domain <domain>/status]; lang [fa/en/zh/ru]; fix/fix-all/fix-caddyfile/fix-config.json; in/import xray/v2ray; gen JSON only; no-auto-tls without Caddy; debug; bin core command|cert [self/domain <domain>/status] 证书；lang [fa/en/zh/ru] 语言；fix/fix-all/fix-caddyfile/fix-config.json；in/import 导入 xray/v2ray；gen 只输出 JSON；no-auto-tls 不用 Caddy；debug；bin 透传核心命令|cert [self/domain <domain>/status]; lang [fa/en/zh/ru]; fix/fix-all/fix-caddyfile/fix-config.json; in/import xray/v2ray; gen только JSON; no-auto-tls без Caddy; debug; bin команда ядра
about_ref|این پروژه با الهام از 233boy/sing-box به‌صورت مستقل پیاده‌سازی شده و تحت GPL-3.0 منتشر می‌شود|This project is an independent implementation inspired by 233boy/sing-box, released under GPL-3.0|本项目参考 233boy/sing-box 独立实现，以 GPL-3.0 发布|Этот проект — независимая реализация по мотивам 233boy/sing-box, распространяется по GPL-3.0
install_welcome|به نصب‌کننده SBox-233 خوش آمدید!|Welcome to the SBox-233 installer!|欢迎来到 SBox-233 安装脚本世界哒！|Добро пожаловать в установщик SBox-233!
installing|در حال نصب %s...|Installing %s...|正在安装 %s，请稍候...|Установка: %s...
install_done|نصب انجام شد، گره پیش‌فرض Hysteria2 در بالا نشان داده شد|Installation finished, the default Hysteria2 node is shown above|安装完成，默认 Hysteria2 节点见上方|Установка завершена, узел Hysteria2 по умолчанию показан выше
install_help|کاربرد: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]|Usage: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]|用法: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]|Использование: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]
SB233_I18N
}

# Missing keys fall back to the key itself so a translation gap is visible, not silent.
msg() {
    local key="$1"
    shift
    local fmt="${SB233_MSG[$key]:-$key}"
    # shellcheck disable=SC2059
    printf "$fmt" "$@"
}
