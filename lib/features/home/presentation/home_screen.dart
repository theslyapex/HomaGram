import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/presentation/homagram_branding.dart';
import '../../../app/theme/app_theme.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../auth/data/auth_service.dart';
import '../../auth/data/multi_account_service.dart';
import '../../auth/presentation/add_account_screen.dart';
import '../../admin/data/admin_service.dart';
import '../../admin/presentation/admin_dashboard_screen.dart';
import 'feed_screen.dart';
import 'create_post_screen.dart';
import 'stories_screen.dart';
import 'explore_screen.dart';
import 'public_profile_screen.dart';
import '../../messaging/data/messaging_service.dart';
import '../../messaging/presentation/messaging_screen.dart';
import '../../notifications/presentation/notifications_screen.dart';
import '../../notifications/data/notification_service.dart';
import '../../settings/presentation/settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  int _tab = 0;
  bool _exitDialogOpen = false;
  int _unreadNotifications = 0;
  int _unreadMessages = 0;
  RealtimeChannel? _messageChannel;
  bool _isAdmin = false;
  RealtimeChannel? _notificationChannel;

  @override
  void initState() {
    super.initState();
    _refreshUnread();
    _refreshUnreadMessages();
    _messageChannel = MessagingService.watchInbox(_refreshUnreadMessages);
    _loadAdminAccess();
    final userId = AuthService.client.auth.currentUser?.id;
    if (userId != null) {
      _notificationChannel = AuthService.client
          .channel('home-notification-count-$userId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'notifications',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'recipient_id',
              value: userId,
            ),
            callback: (_) => _refreshUnread(),
          )
          .subscribe();
    }
  }

  Future<void> _loadAdminAccess() async {
    try {
      final allowed = await AdminService.isCurrentUserAdmin();
      if (mounted) setState(() => _isAdmin = allowed);
    } catch (_) {
      if (mounted) setState(() => _isAdmin = false);
    }
  }

  Future<void> _refreshUnread() async {
    try {
      final count = await NotificationService.unreadCount();
      if (mounted && count != _unreadNotifications) {
        setState(() => _unreadNotifications = count);
      }
    } catch (_) {}
  }

  Future<void> _refreshUnreadMessages() async {
    try {
      final conversations = await MessagingService.loadInbox();
      final count = conversations.fold<int>(
        0, (total, item) => total + item.unreadCount,
      );
      if (mounted && count != _unreadMessages) {
        setState(() => _unreadMessages = count);
      }
    } catch (error) {
      debugPrint('Unread message badge refresh failed: $error');
    }
  }

  @override
  void dispose() {
    final messageChannel = _messageChannel;
    if (messageChannel != null) AuthService.client.removeChannel(messageChannel);
    final channel = _notificationChannel;
    if (channel != null) AuthService.client.removeChannel(channel);
    super.dispose();
  }

  Widget _buildNavItem({
    required int index,
    required String label,
    required IconData icon,
    required IconData selectedIcon,
    VoidCallback? onLongPress,
  }) {
    final selected = _tab == index;
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(25),
            onTap: () => setState(() => _tab = index),
            onLongPress: onLongPress,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 3),
              decoration: BoxDecoration(
                color: selected
                    ? scheme.primary.withValues(alpha: .13)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(25),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Icon(
                        selected ? selectedIcon : icon,
                        size: 23,
                        color: selected ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                      if (index == 2 && _unreadMessages > 0)
                        Positioned(
                          right: -11,
                          top: -9,
                          child: Container(
                            width: 19,
                            height: 19,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: const Color(0xFFE53935),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Theme.of(context).colorScheme.surface,
                                width: 1.5,
                              ),
                            ),
                            child: const Text(
                              '!',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                height: 1,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      height: 1.2,
                      fontWeight:
                          selected ? FontWeight.w800 : FontWeight.w600,
                      color:
                          selected ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showAccountSwitcher() async {
    await MultiAccountService.rememberCurrentSession();
    final accounts = await MultiAccountService.listAccounts();
    if (!mounted) return;
    final currentUserId = AuthService.client.auth.currentUser?.id;
    final selected = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final colors = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(_t.accountSwitcherTitle,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
                const SizedBox(height: 5),
                Text(_t.accountSwitcherHint,
                  style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12)),
                const SizedBox(height: 12),
                if (accounts.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(_t.noSavedAccounts, textAlign: TextAlign.center),
                  ),
                ...accounts.map((account) {
                  final active = account.userId == currentUserId;
                  final label = account.displayName.trim().isEmpty
                      ? account.email : account.displayName;
                  final initial = label.isEmpty ? 'H' : label.characters.first.toUpperCase();
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      backgroundColor: active ? colors.primaryContainer : colors.surfaceContainerHighest,
                      backgroundImage: account.avatarUrl == null ? null : NetworkImage(account.avatarUrl!),
                      child: account.avatarUrl == null ? Text(initial, style: TextStyle(
                        color: active ? colors.onPrimaryContainer : colors.onSurfaceVariant,
                        fontWeight: FontWeight.w800)) : null,
                    ),
                    title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(account.email, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: active
                        ? Icon(Icons.check_circle_rounded, color: colors.primary)
                        : const Icon(Icons.swap_horiz_rounded),
                    onTap: () => Navigator.pop(sheetContext, account.userId),
                  );
                }),
                const Divider(height: 18),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: colors.primaryContainer,
                    child: Icon(Icons.person_add_alt_1_rounded, color: colors.onPrimaryContainer),
                  ),
                  title: Text(_t.addAnotherAccount,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: Text(_t.addAccountSubtitle),
                  onTap: () => Navigator.pop(sheetContext, '__add_account__'),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || selected == null) return;
    if (selected == '__add_account__') {
      await Navigator.of(context).push(MaterialPageRoute<bool>(
        builder: (_) => const AddAccountScreen(),
      ));
      return;
    }
    if (selected == currentUserId) return;
    try {
      await MultiAccountService.switchTo(selected);
    } catch (error) {
      debugPrint('Account switch failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.accountSwitchFailed)),
      );
    }
  }

  Future<void> _confirmExit() async {
    if (_exitDialogOpen || !mounted) return;
    _exitDialogOpen = true;
    try {
      final shouldExit = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('خروج از هماگرام'),
          content: const Text('می‌خواهید از برنامه خارج شوید؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('نه'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('آره'),
            ),
          ],
        ),
      );
      if (shouldExit == true && mounted) {
        await SystemNavigator.pop();
      }
    } finally {
      _exitDialogOpen = false;
    }
  }

  Future<void> _showCreateMenu() async {
    final choice = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final colors = Theme.of(sheetContext).colorScheme;
        return Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(30),
            border: Border.all(color: colors.outlineVariant.withValues(alpha: .5)),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .16), blurRadius: 28, offset: const Offset(0, -5))],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 42, height: 4, decoration: BoxDecoration(
                color: colors.outlineVariant, borderRadius: BorderRadius.circular(8))),
              const SizedBox(height: 18),
              Row(children: [
                Container(width: 42, height: 42, decoration: BoxDecoration(
                  color: HomaGramTheme.turquoise.withValues(alpha: .13), borderRadius: BorderRadius.circular(14)),
                  child: const Icon(Icons.add_rounded, color: HomaGramTheme.turquoise, size: 27)),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('خلق کن و به اشتراک بگذار', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                  Text('چه چیزی می‌خواهی منتشر کنی؟', style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant)),
                ])),
              ]),
              const SizedBox(height: 18),
              Row(children: [
                Expanded(child: _CreateActionCard(
                  icon: Icons.auto_awesome_rounded,
                  title: 'استوری',
                  subtitle: 'لحظه‌هایت را به اشتراک بگذار',
                  color: HomaGramTheme.turquoise,
                  onTap: () => Navigator.pop(sheetContext, 0),
                )),
                const SizedBox(width: 12),
                Expanded(child: _CreateActionCard(
                  icon: Icons.collections_rounded,
                  title: 'پست، ریلز و متن',
                  subtitle: 'محتوای تازه منتشر کن',
                  color: const Color(0xFF8B78E6),
                  onTap: () => Navigator.pop(sheetContext, 1),
                )),
              ]),
            ],
          ),
        );
      },
    );
    if (!mounted || choice == null) return;
    final created = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => choice == 0 ? const CreateStoryScreen() : const CreatePostScreen(),
      ),
    );
    if (created == true && mounted) {
      setState(() => _tab = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      const FeedScreen(),
      const ExploreScreen(),
      const MessagingScreen(),
      PublicProfileScreen(userId: AuthService.client.auth.currentUser!.id),
    ];

    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
      extendBody: true,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: 20,
        title: const HomaGramEntrance(
          delay: Duration(milliseconds: 100),
          child: Row(
            children: [
              HomaGramLogo(size: 38),
              SizedBox(width: 8),
              Text(
                'HomaGram',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  letterSpacing: -.4,
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: _t.homeSettings,
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SettingsScreen(),
              ),
            ),
          ),
          IconButton(
            tooltip: _t.homeNotifications,
            icon: Badge(
              isLabelVisible: _unreadNotifications > 0,
              label: Text(
                _unreadNotifications > 99 ? '99+' : '$_unreadNotifications',
              ),
              child: const Icon(Icons.notifications_none_rounded),
            ),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const NotificationsScreen(),
              ),
            ),
          ),
          if (_isAdmin)
            IconButton(
              tooltip: _t.homeAdminPanel,
              icon: const Icon(Icons.admin_panel_settings_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AdminDashboardScreen(),
                ),
              ),
            ),
          const SizedBox(width: 6),
        ],
      ),
      body: HomaGramEntrance(
        delay: const Duration(milliseconds: 90),
        child: IndexedStack(index: _tab, children: pages),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
          child: Align(
            alignment: Alignment.center,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(
                    color: Theme.of(context)
                        .colorScheme
                        .outlineVariant
                        .withValues(alpha: .45),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: Theme.of(context).brightness == Brightness.dark
                            ? .22
                            : .09,
                      ),
                      blurRadius: 24,
                      offset: const Offset(0, 7),
                    ),
                  ],
                ),
                child: SizedBox(
                  height: 66,
                  child: Row(
                  children: [
                    _buildNavItem(
                      index: 0,
                      label: _t.homeTab,
                      icon: Icons.home_outlined,
                      selectedIcon: Icons.home_rounded,
                    ),
                    _buildNavItem(
                      index: 1,
                      label: _t.exploreTitle,
                      icon: Icons.search_rounded,
                      selectedIcon: Icons.explore_rounded,
                    ),
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: 'ایجاد محتوا',
                        child: Center(
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: _showCreateMenu,
                              customBorder: const CircleBorder(),
                              child: Ink(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: const LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [Color(0xFF43D6C5), Color(0xFF159F9A)],
                  ),
                                ),
                                child: const Icon(Icons.add_rounded, color: Colors.white, size: 23),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    _buildNavItem(
                      index: 2,
                      label: _t.homeMessages,
                      icon: Icons.chat_bubble_outline_rounded,
                      selectedIcon: Icons.chat_rounded,
                    ),
                    _buildNavItem(
                      index: 3,
                      label: _t.homeProfile,
                      icon: Icons.person_outline_rounded,
                      selectedIcon: Icons.person_rounded,
                      onLongPress: _showAccountSwitcher,
                    ),
                  ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _CreateActionCard extends StatelessWidget {
  const _CreateActionCard({
    required this.icon, required this.title, required this.subtitle,
    required this.color, required this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: color.withValues(alpha: .09),
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          constraints: const BoxConstraints(minHeight: 142),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: color.withValues(alpha: .24)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(width: 43, height: 43,
              decoration: BoxDecoration(color: color.withValues(alpha: .16), borderRadius: BorderRadius.circular(15)),
              child: Icon(icon, color: color, size: 24)),
            const SizedBox(height: 18),
            Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
            const SizedBox(height: 5),
            Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, height: 1.5, color: colors.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}
