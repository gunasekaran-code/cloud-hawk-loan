import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../theme/app_theme.dart';
import '../../theme/glass_toast.dart';
import 'image_crop/image_crop_screen.dart';

/// Longest side, in pixels, of a picked photo.
const double _kMaxPickSide = 2048;

class AppUpload {
  static final ImagePicker _picker = ImagePicker();

  /// Opens the modal sheet and returns the selected [XFile] (or null if canceled).
  /// Pass a null [successMessage] to skip the "Image Selected" toast.
  ///
  /// After a picture is taken or chosen, a crop screen opens so the user can
  /// crop, zoom and rotate it; the returned file holds the cropped image.
  /// Set [enableCrop] to false to skip it. [circleCrop] locks the crop to a
  /// square with a round guide (profile photos); [cropAspectRatio] locks it
  /// to another ratio. Otherwise the user picks Full, 1:1, 4:3, 3:4 or 16:9.
  static Future<XFile?> showImagePickerModal(
    BuildContext context, {
    String title = 'Update Profile Picture',
    String? successMessage = 'Profile picture updated successfully.',
    bool enableCrop = true,
    bool circleCrop = false,
    double? cropAspectRatio,
  }) async {
    final XFile? selectedFile = await showModalBottomSheet<XFile?>(
      context: context,
      backgroundColor: AppColors.kSurface,
      isScrollControlled: true, // 1. Added this to allow dynamic sizing based on content
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 24.0,
              right: 24.0,
              top: 24.0,
              // 2. Added bottom padding to account for system navigation if SafeArea isn't enough
              bottom: MediaQuery.of(context).viewInsets.bottom + 24.0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min, // 3. Ensures it only takes the required height
              children: [
                // Drag Handle
                Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 24),
                  decoration: BoxDecoration(
                    color: AppColors.kBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.kTextDark,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 24),

                // Camera Option
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 24,
                    backgroundColor: AppColors.kGold.withValues(alpha: 0.15),
                    child: const Icon(Icons.photo_camera_rounded, color: AppColors.kGoldDark),
                  ),
                  title: const Text(
                    'Open Camera',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.kTextDark),
                  ),
                  subtitle: const Text(
                    'Take a new picture',
                    style: TextStyle(fontSize: 13, color: AppColors.kTextMuted),
                  ),
                  onTap: () async {
                    try {
                      final XFile? image = await _picker.pickImage(
                        source: ImageSource.camera,
                        imageQuality: 85,
                        // Phone cameras shoot 12 MP+; resizing here (natively)
                        // keeps cropping and uploading fast.
                        maxWidth: _kMaxPickSide,
                        maxHeight: _kMaxPickSide,
                      );
                      if (context.mounted) {
                        Navigator.pop(context, image);
                      }
                    } catch (e) {
                      if (context.mounted) Navigator.pop(context);
                      ToastService.show(
                        title: 'Camera Error',
                        message: 'Could not access the camera.',
                        type: ToastType.error,
                      );
                    }
                  },
                ),

                const SizedBox(height: 8),

                // Gallery Option
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 24,
                    backgroundColor: AppColors.kGold.withValues(alpha: 0.15),
                    child: const Icon(Icons.image_rounded, color: AppColors.kGoldDark),
                  ),
                  title: const Text(
                    'Upload Image',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.kTextDark),
                  ),
                  subtitle: const Text(
                    'Choose from your gallery',
                    style: TextStyle(fontSize: 13, color: AppColors.kTextMuted),
                  ),
                  onTap: () async {
                    try {
                      final XFile? image = await _picker.pickImage(
                        source: ImageSource.gallery,
                        imageQuality: 85,
                        // Phone cameras shoot 12 MP+; resizing here (natively)
                        // keeps cropping and uploading fast.
                        maxWidth: _kMaxPickSide,
                        maxHeight: _kMaxPickSide,
                      );
                      if (context.mounted) {
                        Navigator.pop(context, image);
                      }
                    } catch (e) {
                      if (context.mounted) Navigator.pop(context);
                      ToastService.show(
                        title: 'Gallery Error',
                        message: 'Could not access the gallery.',
                        type: ToastType.error,
                      );
                    }
                  },
                ),

                const SizedBox(height: 24),

                // Cancel Button
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.kTextMuted,
                      side: BorderSide(color: AppColors.kBorder.withValues(alpha: 0.5)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    onPressed: () => Navigator.pop(context, null),
                    child: const Text('Cancel', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    XFile? result = selectedFile;
    if (selectedFile != null && enableCrop) {
      if (!context.mounted) return null;
      result = await cropImage(
        context,
        selectedFile,
        circle: circleCrop,
        aspectRatio: cropAspectRatio,
      );
    }

    if (result != null && successMessage != null) {
      ToastService.show(
        title: 'Image Selected',
        message: successMessage,
        type: ToastType.success,
      );
    }

    return result;
  }

  /// Opens the crop screen for [file] and returns the cropped image, or null
  /// if the user backs out. Usable on its own for images picked elsewhere.
  static Future<XFile?> cropImage(
    BuildContext context,
    XFile file, {
    bool circle = false,
    double? aspectRatio,
  }) async {
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      ToastService.show(
        title: 'Image Error',
        message: 'Could not read the selected image.',
        type: ToastType.error,
      );
      return null;
    }
    if (!context.mounted) return null;

    final cropped = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ImageCropScreen(
          bytes: bytes,
          circle: circle,
          aspectRatio: aspectRatio,
          // Profile photos only ever show small; keep them light.
          maxOutputSide: circle ? 1024 : 2048,
        ),
      ),
    );
    if (cropped == null) return null;

    // The cropper keeps PNGs as PNG and writes everything else as JPEG;
    // name and type the file to match so callers that look at either
    // still get it right.
    final isPng = isPngBytes(cropped);
    final dot = file.name.lastIndexOf('.');
    final baseName = dot > 0 ? file.name.substring(0, dot) : 'image';
    return XFile.fromData(
      cropped,
      name: '$baseName${isPng ? '.png' : '.jpg'}',
      mimeType: isPng ? 'image/png' : 'image/jpeg',
      length: cropped.length,
    );
  }
}
