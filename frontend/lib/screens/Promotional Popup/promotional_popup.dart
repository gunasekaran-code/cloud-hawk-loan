import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../models/promo_popup.dart';
import '../../models/user_role.dart';
import '../../routes/app_routes.dart';
import '../../services/promo_popup_api_service.dart';
import '../../services/session_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/confirm_dialog.dart';
import '../../theme/glass_toast.dart';
import '../../widgets/app_shell.dart';
import '../../widgets/page_header.dart';
import '../../widgets/app_loader.dart';

String formatDate(DateTime d) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr',
    'May', 'Jun', 'Jul', 'Aug',
    'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final dd = d.day.toString().padLeft(2, '0');
  return '$dd ${months[d.month - 1]}${d.year}';
}

class _Breakpoints {
  static const double narrow = 380;
  static const double phone = 600;
}

bool _isNarrow(double width) => width < _Breakpoints.narrow;
bool _isTablet(double width) => width >= _Breakpoints.phone;

Future<void> showActivePromoPopup(BuildContext context) async {
  if (!SessionService.instance.claimPromoPopupAttempt()) return;

  PromoPopup? activePopup;
  try {
    final popups = await PromoPopupApiService.fetchPopups();
    for (final popup in popups) {
      if (popup.isActive && _isRenderableImage(popup.imageUrl)) {
        activePopup = popup;
        break;
      }
    }
  } catch (_) {
    return;
  }

  if (!context.mounted || activePopup == null) return;

  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierColor: AppColors.ink950.withValues(alpha: 0.82),
    builder: (dialogContext) {
      final screenSize = MediaQuery.of(dialogContext).size;
      final bool tablet = _isTablet(screenSize.width);
      // Phone: nearly full width. Tablet: larger card, capped so it doesn't
      // stretch edge to edge. Height leaves room for the close button.
      final double maxDialogWidth = tablet
          ? (screenSize.width * 0.7).clamp(420.0, 560.0)
          : screenSize.width - 24;
      final double maxDialogHeight =
          screenSize.height * (tablet ? 0.85 : 0.8) - 40;

      const goldLight = AppColors.kGoldLight;
      const goldMid = AppColors.kGold;

      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.topCenter,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxDialogWidth,
                maxHeight: maxDialogHeight,
              ),
              child: Container(
                // Outer gold gradient frame
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.gold600, AppColors.gold500],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: goldMid.withValues(alpha: 0.45),
                      blurRadius: 24,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: Container(
                  // Thin dark blue inlay so the gold reads as a "frame" edge
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    color: AppColors.ink900,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: Stack(
                      children: [
                        Container(
                          color: AppColors.kSurface,
                          child: _PromoPopupImage(
                            imageUrl: activePopup!.imageUrl,
                            placeholderWidth: maxDialogWidth,
                          ),
                        ),
                        // Advertisement ribbon
                        Positioned(
                          top: 10,
                          left: 10,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                colors: [AppColors.gold600, AppColors.gold500],
                              ),
                              borderRadius: BorderRadius.circular(99),
                              boxShadow: const [
                                BoxShadow(
                                    color: AppColors.ink900,
                                    blurRadius: 4,
                                    offset: Offset(0, 2)),
                              ],
                            ),
                            child: const Text(
                              'ADVERTISEMENT',
                              style: TextStyle(
                                color: AppColors.ink950,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Close button, gold-ringed with dark blue core to match frame
            Positioned(
              top: -18,
              right: -6,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    colors: [AppColors.gold600, AppColors.gold500],
                  ),
                  boxShadow: [
                    BoxShadow(
                        color: AppColors.ink900.withValues(alpha: 0.4),
                        blurRadius: 8,
                        offset: const Offset(0, 3)),
                  ],
                ),
                padding: const EdgeInsets.all(2.5),
                child: Material(
                  color: AppColors.ink900,
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: 'Close advertisement',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    icon: const Icon(Icons.close, color: goldLight, size: 20),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

bool _isRenderableImage(String imageUrl) =>
    imageUrl.startsWith('http') || imageUrl.startsWith('data:image');

class PromoPopupScreen extends StatefulWidget {
  const PromoPopupScreen({super.key});

  @override
  State<PromoPopupScreen> createState() => _PromoPopupScreenState();
}

class _PromoPopupScreenState extends State<PromoPopupScreen> {
  bool _isLoading = true;
  String? _loadError;
  List<PromoPopup> _popups = [];

  bool get _isAdmin =>
      SessionService.instance.role == UserRole.admin ||
      SessionService.instance.role == UserRole.owner;

  PromoPopup? get _activeBanner {
    try {
      return _popups.firstWhere((p) => p.isActive);
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final popups = await PromoPopupApiService.fetchPopups();
      // Sort by creation date descending
      popups.sort((a, b) => b.createdAt.compareTo(a.createdAt));

      if (!mounted) return;
      setState(() {
        _popups = popups;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.toString();
        _isLoading = false;
      });
      ToastService.show(
        title: 'Failed to load popups',
        message: e.toString(),
        type: ToastType.error,
      );
    }
  }

  Future<void> _openManageDialog({PromoPopup? existing}) async {
    final isTabletScreen = _isTablet(MediaQuery.of(context).size.width);

    final bool? result;
    if (isTabletScreen) {
      // Clean centered modal dialog on tablet/desktop
      result = await showDialog<bool>(
        context: context,
        barrierColor: AppColors.ink900.withValues(alpha: 0.45),
        builder: (context) => Dialog(
          backgroundColor: AppColors.kSurface,
          surfaceTintColor: Colors.transparent,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: SingleChildScrollView(
              child: _PromoPopupFormDialog(existing: existing),
            ),
          ),
        ),
      );
    } else {
      // Bottom sheet on mobile phones
      result = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: AppColors.ink900.withValues(alpha: 0.45),
        constraints: const BoxConstraints(maxWidth: 640),
        builder: (context) => _buildSheetFrame(
          child: _PromoPopupFormDialog(existing: existing),
        ),
      );
    }

    if (result == true) {
      await _loadData();
    }
  }

  Future<void> _togglePublishState(PromoPopup popup, bool makeActive) async {
    try {
      if (makeActive) {
        // Backend has no exclusivity rule on `is_active`, so enforce
        // "only one live banner at a time" from the frontend: deactivate
        // every other currently-active banner before activating this one.
        final othersToDeactivate =
            _popups.where((p) => p.id != popup.id && p.isActive);
        for (final other in othersToDeactivate) {
          await PromoPopupApiService.toggleActive(other.id, false);
        }
      }
      await PromoPopupApiService.toggleActive(popup.id, makeActive);
      await _loadData();
      ToastService.show(
        title: makeActive ? 'Banner Published' : 'Banner Deactivated',
        message: popup.title,
        type: ToastType.success,
      );
    } catch (e) {
      ToastService.show(
        title: 'Update failed',
        message: e.toString(),
        type: ToastType.error,
      );
    }
  }

  Future<void> _deleteBanner(PromoPopup popup) async {
    final confirmed = await AppConfirmDialog.show(
      context: context,
      title: 'Delete Poster Banner?',
      message:
          'Are you sure you want to delete "${popup.title}" from history? It will be moved to the Recycle Bin and can be restored later.',
      confirmLabel: 'Delete Poster',
      confirmButtonColor: AppColors.kDanger,
    );

    if (confirmed == true) {
      try {
        await PromoPopupApiService.deletePopup(popup.id);
        await _loadData();
        ToastService.show(
          title: 'Banner deleted',
          message: popup.title,
          type: ToastType.success,
        );
      } catch (e) {
        ToastService.show(
          title: 'Delete failed',
          message: e.toString(),
          type: ToastType.error,
        );
      }
    }
  }

  Widget _buildSheetFrame({required Widget child}) {
    final double keyboardPadding = MediaQuery.of(context).viewInsets.bottom;
    final double maxSheetHeight = MediaQuery.of(context).size.height * 0.9;

    return Padding(
      padding: EdgeInsets.only(bottom: keyboardPadding),
      child: Container(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        decoration: BoxDecoration(
          color: AppColors.kSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          boxShadow: [
            BoxShadow(
              color: AppColors.ink900.withValues(alpha: 0.25),
              blurRadius: 20,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(child: child),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {

    return AppShell(
      currentRoute: AppRoutes.promotionalPopup,
      title: _isAdmin ? 'Promotional Popup' : 'Latest Offers',
      body: Container(
        color: Colors.transparent,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final narrow = _isNarrow(width);
            final tablet = _isTablet(width);
            final basePad = narrow ? 14.0 : (tablet ? 24.0 : 16.0);
            // On wide tablets/desktops, cap the content width and center it.
            const maxContentWidth = 1040.0;
            final hPad = width > maxContentWidth + basePad * 2
                ? (width - maxContentWidth) / 2
                : basePad;

            return RefreshIndicator(
              onRefresh: _loadData,
              child: _isLoading
                  ? const AppLoader()
                  : _loadError != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_loadError!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        color: AppColors.kDanger)),
                                const SizedBox(height: 12),
                                ElevatedButton(
                                    onPressed: _loadData,
                                    child: const Text('Retry')),
                              ],
                            ),
                          ),
                        )
                      : ListView(
                          padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 32),
                          children: [
                            PageHeader(
                              title: _isAdmin
                                  ? 'Promotional Popup'
                                  : 'Latest Offers',
                              subtitle: _isAdmin
                                  ? 'Manage website promotional banners, upload new posters, and track banner history in real time.'
                                  : 'View the latest promotional offers from Cloud Hawk.',
                            ),
                            if (_isAdmin) ...[
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  ElevatedButton.icon(
                                    onPressed: () => _openManageDialog(),
                                    icon: const Icon(Icons.add, size: 18),
                                    label: const Text(
                                      'Upload New Banner',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w600),
                                    ),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.kGold,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20, vertical: 14),
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: _isLoading ? null : _loadData,
                                    tooltip: 'Refresh',
                                    style: IconButton.styleFrom(
                                      backgroundColor: AppColors.kSurface,
                                      side: const BorderSide(
                                          color: AppColors.kBorder),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      padding: const EdgeInsets.all(12),
                                    ),
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 20,
                                      color: AppColors.kTextDark,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 20),
                            _ActiveBannerHero(
                              activeBanner: _activeBanner,
                              isAdmin: _isAdmin,
                              onUpload:
                                  _isAdmin ? () => _openManageDialog() : null,
                              onDisable: _isAdmin && _activeBanner != null
                                  ? () => _togglePublishState(
                                      _activeBanner!, false)
                                  : null,
                              narrow: narrow,
                              tablet: tablet,
                            ),
                            const SizedBox(height: 24),
                            if (_isAdmin)
                              Container(
                                padding: EdgeInsets.all(narrow ? 14 : 20),
                                decoration: BoxDecoration(
                                  color: AppColors.kGlass,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: AppColors.kGlassBorder),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(8),
                                          decoration: BoxDecoration(
                                            color: AppColors.gold50,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                                color: AppColors.gold200),
                                          ),
                                          child: const Icon(
                                              Icons.calendar_today_outlined,
                                              size: 18,
                                              color: AppColors.kGoldDark),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            'Promotional Banner History (${_popups.length})',
                                            style: TextStyle(
                                              fontSize: narrow ? 16 : 18,
                                              fontWeight: FontWeight.w800,
                                              color: AppColors.kTextDark,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    const Text(
                                      "All past uploaded posters and promotional campaign banners. Click 'Publish Live' to switch active poster.",
                                      style: TextStyle(
                                          color: AppColors.kTextMuted,
                                          fontSize: 13,
                                          height: 1.4),
                                    ),
                                    const SizedBox(height: 16),
                                    const Divider(
                                        color: AppColors.kBorder, height: 1),
                                    const SizedBox(height: 16),
                                    if (_popups.isEmpty)
                                      const Padding(
                                        padding:
                                            EdgeInsets.symmetric(vertical: 32),
                                        child: Center(
                                          child: Text(
                                            'No banner history available.',
                                            style: TextStyle(
                                                color: AppColors.kTextMuted),
                                          ),
                                        ),
                                      )
                                    else
                                      // 1 column on phones, 2 on tablets, 3 on wide screens
                                      LayoutBuilder(builder: (context, box) {
                                        final cols = box.maxWidth >= 860
                                            ? 3
                                            : (box.maxWidth >= 540 ? 2 : 1);
                                        const gap = 16.0;
                                        final itemWidth =
                                            ((box.maxWidth - gap * (cols - 1)) /
                                                    cols)
                                                .floorToDouble();
                                        return Wrap(
                                          spacing: gap,
                                          runSpacing: gap,
                                          children: _popups
                                              .map((p) => SizedBox(
                                                    width: itemWidth,
                                                    child: _HistoryCard(
                                                      popup: p,
                                                      narrow: narrow,
                                                      onEdit: () =>
                                                          _openManageDialog(
                                                              existing: p),
                                                      onDelete: () =>
                                                          _deleteBanner(p),
                                                      onToggleActive: () =>
                                                          _togglePublishState(
                                                              p, !p.isActive),
                                                    ),
                                                  ))
                                              .toList(),
                                        );
                                      }),
                                  ],
                                ),
                              ),
                          ],
                        ),
            );
          },
        ),
      ),
    );
  }
}

/// -----------------------------------------------------------------------
/// HERO SECTION — Brand Blue & Gold Gradient (No Purple)
/// -----------------------------------------------------------------------
class _ActiveBannerHero extends StatelessWidget {
  final PromoPopup? activeBanner;
  final bool isAdmin;
  final VoidCallback? onUpload;
  final VoidCallback? onDisable;
  final bool narrow;
  final bool tablet;

  const _ActiveBannerHero({
    this.activeBanner,
    required this.isAdmin,
    required this.onUpload,
    required this.onDisable,
    required this.narrow,
    this.tablet = false,
  });

  @override
  Widget build(BuildContext context) {
    final bool hasActive = activeBanner != null;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(narrow ? 18 : 26),
      decoration: BoxDecoration(
        // Rich Blue to Gold-Tinted Navy Gradient
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.ink900, // Deep Signature Blue
            AppColors.ink800, // Rich Navy Blue
            AppColors.ink700, // Brand Header Blue
          ],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: AppColors.kGold.withValues(alpha: 0.35),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.ink900.withValues(alpha: 0.18),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.kGold.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                      color: AppColors.kGoldLight.withValues(alpha: 0.45)),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_awesome,
                        size: 14, color: AppColors.kGoldLight),
                    SizedBox(width: 6),
                    Text(
                      'LIVE ACTIVE BANNER',
                      style: TextStyle(
                          color: AppColors.gold100,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5),
                    ),
                  ],
                ),
              ),
              if (hasActive)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.kSuccess,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: const Text(
                    'Active Live',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            hasActive ? activeBanner!.title : 'No Banner Currently Active',
            style: TextStyle(
              color: Colors.white,
              fontSize: narrow ? 19 : (tablet ? 24 : 22),
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            hasActive
                ? isAdmin
                    ? 'This banner poster is currently popping up live on the website for visitors.'
                    : 'This promotional offer is currently live for you.'
                : isAdmin
                    ? 'Turn ON an existing banner from history or upload a new poster banner to enable live website popup.'
                    : 'There is no active promotional offer right now.',
            style: const TextStyle(
                color: AppColors.ink200, fontSize: 13.5, height: 1.4),
          ),
          const SizedBox(height: 22),
          if (hasActive && isAdmin)
            _buildActiveControls(context)
          else if (hasActive && !isAdmin)
            GestureDetector(
              onTap: () => _showImagePreview(context, activeBanner!.imageUrl),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: _BannerImage(
                  imageUrl: activeBanner!.imageUrl,
                  width: double.infinity,
                  height: tablet ? 240 : 180,
                ),
              ),
            )
          else if (isAdmin)
            ElevatedButton.icon(
              onPressed: onUpload,
              icon: const Icon(Icons.add, color: Colors.white, size: 18),
              label: const Text('Upload Poster',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.kGold,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              ),
            ),
        ],
      ),
    );
  }

  /// Preview + action buttons. Stacked on phones, side-by-side on tablets.
  Widget _buildActiveControls(BuildContext context) {
    final buttons = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ElevatedButton.icon(
          onPressed: onDisable,
          icon: const Icon(Icons.power_settings_new, size: 18),
          label: const Text('Disable Live Popup',
              style: TextStyle(fontWeight: FontWeight.w600)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.kDanger,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: onUpload,
          icon: const Icon(Icons.add, size: 18, color: AppColors.kGoldLight),
          label: const Text('Upload Poster',
              style: TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w600)),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            side: BorderSide(
                color: AppColors.kGoldLight.withValues(alpha: 0.5)),
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
      ],
    );

    Widget preview({required double width, required double height}) =>
        GestureDetector(
          onTap: () => _showImagePreview(context, activeBanner!.imageUrl),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: AppColors.kGoldLight.withValues(alpha: 0.4)),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: _BannerImage(
                imageUrl: activeBanner!.imageUrl,
                width: width,
                height: height,
              ),
            ),
          ),
        );

    return LayoutBuilder(
      builder: (context, box) {
        final stackVertically = box.maxWidth < 460;
        if (stackVertically) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              preview(width: double.infinity, height: 160),
              const SizedBox(height: 16),
              buttons,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            preview(
              width: tablet ? 220 : 160,
              height: tablet ? 130 : 108,
            ),
            const SizedBox(width: 16),
            Expanded(child: buttons),
          ],
        );
      },
    );
  }
}

/// -----------------------------------------------------------------------
/// HISTORY LIST CARD
/// -----------------------------------------------------------------------
class _HistoryCard extends StatelessWidget {
  final PromoPopup popup;
  final bool narrow;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onToggleActive;

  const _HistoryCard({
    required this.popup,
    required this.narrow,
    required this.onEdit,
    required this.onDelete,
    required this.onToggleActive,
  });

  @override
  Widget build(BuildContext context) {
    final borderColor =
        popup.isActive ? AppColors.kSuccess : AppColors.kBorder;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: popup.isActive ? 1.5 : 1),
        boxShadow: [
          BoxShadow(
            color: AppColors.ink900.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Banner Image preview
          GestureDetector(
            onTap: () => _showImagePreview(context, popup.imageUrl),
            child: Padding(
              padding: const EdgeInsets.all(12.0),
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _BannerImage(
                      imageUrl: popup.imageUrl,
                      width: double.infinity,
                      height: 160,
                    ),
                  ),
                  if (popup.isActive)
                    Positioned(
                      top: 10,
                      left: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.kSuccess,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome,
                                color: Colors.white, size: 12),
                            SizedBox(width: 4),
                            Text('LIVE ACTIVE',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        popup.title,
                        style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppColors.kTextDark),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: popup.isActive
                            ? AppColors.kSuccess.withValues(alpha: 0.12)
                            : AppColors.ink100,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        popup.isActive ? 'Active' : 'Inactive',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: popup.isActive
                              ? AppColors.kSuccess
                              : AppColors.kTextMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.calendar_today_outlined,
                        size: 13, color: AppColors.kTextMuted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${formatDate(popup.createdAt)} • By ${popup.createdBy ?? 'Admin'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5, color: AppColors.kTextMuted),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: popup.isActive
                          ? OutlinedButton.icon(
                              onPressed: onToggleActive,
                              icon: const Icon(Icons.power_settings_new,
                                  size: 18),
                              label: const Text('Deactivate'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColors.kDanger,
                                side:
                                    const BorderSide(color: AppColors.kDanger),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                              ),
                            )
                          : ElevatedButton.icon(
                              onPressed: onToggleActive,
                              icon: const Icon(Icons.power_settings_new,
                                  size: 18),
                              label: const Text('Publish Live',
                                  style:
                                      TextStyle(fontWeight: FontWeight.w600)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.kGold,
                                foregroundColor: Colors.white,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                              ),
                            ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      icon: const Icon(Icons.edit_outlined,
                          size: 20, color: AppColors.kTextMuted),
                      onPressed: onEdit,
                      tooltip: 'Edit',
                      visualDensity: VisualDensity.compact,
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline,
                          size: 20, color: AppColors.kDanger),
                      onPressed: onDelete,
                      tooltip: 'Delete',
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                )
              ],
            ),
          )
        ],
      ),
    );
  }
}

/// -----------------------------------------------------------------------
/// UPLOAD / EDIT FORM DIALOG — Styled with Gold & Blue Theme
/// -----------------------------------------------------------------------
class _PromoPopupFormDialog extends StatefulWidget {
  final PromoPopup? existing;
  const _PromoPopupFormDialog({this.existing});

  @override
  State<_PromoPopupFormDialog> createState() => _PromoPopupFormDialogState();
}

class _PromoPopupFormDialogState extends State<_PromoPopupFormDialog> {
  final _titleController = TextEditingController();
  final _urlController = TextEditingController();

  bool _publishLive = false;
  bool _isSaving = false;
  String? _selectedImageBase64;

  @override
  void initState() {
    super.initState();
    if (widget.existing != null) {
      _titleController.text = widget.existing!.title;
      _urlController.text = widget.existing!.targetUrl ?? '';
      _publishLive = widget.existing!.isActive;
      _selectedImageBase64 = widget.existing!.imageUrl;
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (image == null) return;

    final bytes = await image.readAsBytes();
    final extension =
        image.name.toLowerCase().endsWith('.png') ? 'png' : 'jpeg';
    setState(() {
      _selectedImageBase64 =
          'data:image/$extension;base64,${base64Encode(bytes)}';
    });
  }

  Future<void> _save() async {
    if (_titleController.text.trim().isEmpty) {
      ToastService.show(
          title: 'Validation Error',
          message: 'Campaign title is required',
          type: ToastType.error);
      return;
    }
    if (_selectedImageBase64 == null || _selectedImageBase64!.isEmpty) {
      ToastService.show(
          title: 'Validation Error',
          message: 'Poster image is required',
          type: ToastType.error);
      return;
    }

    setState(() => _isSaving = true);

    try {
      final payload = {
        'title': _titleController.text.trim(),
        'image_url': _selectedImageBase64,
        'target_url': _urlController.text.trim().isEmpty
            ? null
            : _urlController.text.trim(),
        'is_active': _publishLive,
      };

      if (widget.existing != null) {
        await PromoPopupApiService.updatePopup(widget.existing!.id, payload);
        ToastService.show(
            title: 'Success',
            message: 'Poster updated',
            type: ToastType.success);
      } else {
        await PromoPopupApiService.createPopup(payload);
        ToastService.show(
            title: 'Success',
            message: 'New poster uploaded',
            type: ToastType.success);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      ToastService.show(
          title: 'Error saving', message: e.toString(), type: ToastType.error);
      setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;

    return LayoutBuilder(builder: (context, constraints) {
      final isNarrow = constraints.maxWidth < 420;

      return Padding(
        padding: EdgeInsets.all(isNarrow ? 16.0 : 24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.gold50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.gold200),
                  ),
                  child: const Icon(Icons.campaign_outlined,
                      size: 20, color: AppColors.kGoldDark),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    isEdit
                        ? 'Edit Promotional Poster'
                        : 'Upload New Promotional Poster',
                    style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.kTextDark),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded,
                      color: AppColors.kTextMuted),
                  onPressed: () => Navigator.pop(context),
                )
              ],
            ),
            const SizedBox(height: 16),
            const Divider(color: AppColors.kBorder, height: 1),
            const SizedBox(height: 16),
            const Text('POSTER CAMPAIGN TITLE',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: AppColors.kTextMuted)),
            const SizedBox(height: 8),
            TextField(
              controller: _titleController,
              style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
              decoration: const InputDecoration(
                hintText: 'e.g. Festival Special Offer / Vehicle Scheme',
              ),
            ),
            const SizedBox(height: 20),
            const Text('POSTER BANNER IMAGE',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: AppColors.kTextMuted)),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.kBackground,
                border: Border.all(color: AppColors.kBorder),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  if (_selectedImageBase64 != null) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: _BannerImage(
                          imageUrl: _selectedImageBase64!,
                          width: double.infinity,
                          height: 150),
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: _pickImage,
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: const Text('Replace Image'),
                    ),
                  ] else ...[
                    Container(
                      height: 120,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: AppColors.ink900,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.image_outlined,
                                color: AppColors.ink300, size: 32),
                            SizedBox(height: 8),
                            Text('No Image Selected',
                                style: TextStyle(
                                    color: AppColors.ink300, fontSize: 13)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      onPressed: _pickImage,
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: const Text('Select Image File'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  const Text('Supports PNG/JPG images (e.g. 1000px wide).',
                      style:
                          TextStyle(fontSize: 11, color: AppColors.kTextMuted)),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const Text('TARGET LINK URL (OPTIONAL)',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: AppColors.kTextMuted)),
            const SizedBox(height: 8),
            TextField(
              controller: _urlController,
              style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
              decoration: const InputDecoration(
                hintText: 'e.g. https://vamananv.com/offers or /chits',
              ),
            ),
            const SizedBox(height: 6),
            const Text(
                'Optional: URL opened when a visitor clicks on the poster banner modal.',
                style: TextStyle(fontSize: 11.5, color: AppColors.kTextMuted)),
            const SizedBox(height: 20),
            // Blue & Gold tinted toggle box (Replaced Purple)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.ink50,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.kBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Publish Live Immediately',
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppColors.kTextDark)),
                        SizedBox(height: 2),
                        Text(
                            'Sets this poster active as the live website popup modal.',
                            style: TextStyle(
                                fontSize: 11.5, color: AppColors.kTextMuted)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Switch(
                    value: _publishLive,
                    activeThumbColor: AppColors.kGold,
                    activeTrackColor: AppColors.gold200,
                    onChanged: (val) => setState(() => _publishLive = val),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            if (isNarrow)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ElevatedButton.icon(
                    onPressed: _isSaving ? null : _save,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.check_circle_outline, size: 18),
                    label: Text(
                      isEdit ? 'Save Changes' : 'Upload & Save',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.kGold,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 15),
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 15),
                    ),
                    child: const Text('Cancel',
                        style: TextStyle(
                            color: AppColors.kTextDark,
                            fontWeight: FontWeight.w700)),
                  ),
                ],
              )
            else
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  OutlinedButton(
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 22, vertical: 15),
                    ),
                    child: const Text('Cancel',
                        style: TextStyle(
                            color: AppColors.kTextDark,
                            fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: _isSaving ? null : _save,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.check_circle_outline, size: 18),
                    label: Text(
                      isEdit ? 'Save Changes' : 'Upload & Save',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.kGold,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 15),
                    ),
                  ),
                ],
              ),
          ],
        ),
      );
    });
  }
}

/// -----------------------------------------------------------------------
/// UTILS
/// -----------------------------------------------------------------------

class _PromoPopupImage extends StatefulWidget {
  final String imageUrl;
  final double placeholderWidth;

  const _PromoPopupImage({
    required this.imageUrl,
    required this.placeholderWidth,
  });

  @override
  State<_PromoPopupImage> createState() => _PromoPopupImageState();
}

class _PromoPopupImageState extends State<_PromoPopupImage> {
  ImageProvider? _provider;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  double? _aspectRatio;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _PromoPopupImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _detach();
      _aspectRatio = null;
      _failed = false;
      _resolve();
    }
  }

  void _resolve() {
    try {
      if (widget.imageUrl.startsWith('http')) {
        _provider = NetworkImage(widget.imageUrl);
      } else if (widget.imageUrl.startsWith('data:image')) {
        _provider = MemoryImage(base64Decode(widget.imageUrl.split(',').last));
      }
    } catch (_) {
      _provider = null;
    }
    if (_provider == null) {
      _failed = true;
      return;
    }

    _listener = ImageStreamListener(
      (info, _) {
        if (!mounted) return;
        final w = info.image.width.toDouble();
        final h = info.image.height.toDouble();
        setState(() => _aspectRatio = (w > 0 && h > 0) ? w / h : 1);
      },
      onError: (_, __) {
        if (!mounted) return;
        setState(() => _failed = true);
      },
    );
    _stream = _provider!.resolve(ImageConfiguration.empty)
      ..addListener(_listener!);
  }

  void _detach() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return SizedBox(
        width: widget.placeholderWidth,
        height: 220,
        child: const Center(
          child:
              Icon(Icons.broken_image, color: AppColors.kTextMuted, size: 40),
        ),
      );
    }
    if (_aspectRatio == null) {
      return SizedBox(
        width: widget.placeholderWidth,
        height: 220,
        child: const AppLoader(),
      );
    }
    return AspectRatio(
      aspectRatio: _aspectRatio!,
      child: Image(image: _provider!, fit: BoxFit.contain),
    );
  }
}

/// Safely renders network vs base64 images
class _BannerImage extends StatelessWidget {
  final String imageUrl;
  final double width;
  final double height;
  final BoxFit fit;

  const _BannerImage({
    required this.imageUrl,
    required this.width,
    required this.height,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    if (imageUrl.startsWith('http')) {
      return Image.network(
        imageUrl,
        width: width,
        height: height,
        fit: fit,
        errorBuilder: (_, __, ___) => _errorPlaceholder(),
      );
    } else if (imageUrl.startsWith('data:image')) {
      try {
        final base64Str = imageUrl.split(',').last;
        return Image.memory(base64Decode(base64Str),
            width: width, height: height, fit: fit);
      } catch (e) {
        return _errorPlaceholder();
      }
    }
    return _errorPlaceholder();
  }

  Widget _errorPlaceholder() => Container(
        width: width,
        height: height,
        color: AppColors.ink100,
        child: const Icon(Icons.broken_image, color: AppColors.kTextMuted),
      );
}

/// Modal for clicking an image to see it full screen
void _showImagePreview(BuildContext context, String imageUrl) {
  showDialog(
    context: context,
    barrierColor: AppColors.ink950.withValues(alpha: 0.85),
    builder: (context) {
      final screen = MediaQuery.of(context).size;
      final double maxWidth = _isTablet(screen.width)
          ? (screen.width * 0.8).clamp(420.0, 720.0)
          : screen.width - 32;
      final double maxHeight = screen.height * 0.85 - 32;
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            ConstrainedBox(
              constraints:
                  BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: _PromoPopupImage(
                    imageUrl: imageUrl, placeholderWidth: maxWidth),
              ),
            ),
            Positioned(
              top: -16,
              right: -16,
              child: FloatingActionButton.small(
                onPressed: () => Navigator.pop(context),
                backgroundColor: AppColors.kSurface,
                child: const Icon(Icons.close, color: AppColors.kTextDark),
              ),
            ),
          ],
        ),
      );
    },
  );
}