# MaskEditor

**MaskEditor** is a native iPad app for manually refining pixel-level segmentation masks with Apple Pencil. It displays a source RGB image together with its grayscale mask and provides precise brush and eraser tools, zoom, undo/redo, and convenient navigation between image–mask pairs.

The project includes the complete **Xcode source code**, a Metal-powered canvas, a small web interface for transferring PNG files over a local network, and two sample IMAGE/MASK pairs. No online account or cloud API is required.

## Requirements

- A Mac with Xcode and an iPadOS SDK supporting **iPadOS 17 or later**.
- An iPad running **iPadOS 17 or later**; Apple Pencil is recommended.
- An Apple Account / development team for signing the app in Xcode.
- For browser-based file transfer: an iPad and a Mac/Windows computer connected to the same accessible local network.

## Install on iPad using Xcode

1. Download this repository (GitHub **Code → Download ZIP**) and extract it, or clone it with Git.
2. Open **`MaskEditor.xcodeproj`** in Xcode on your Mac.
3. Select the **MaskEditor** target, then open **Signing & Capabilities**. Enable **Automatically manage signing**, and choose your own **Team**.
4. In the same target settings, change the example bundle identifier (`com.example.MaskEditor`) to a unique identifier belonging to you, if required by Xcode.
5. Connect your iPad to the Mac, select it as the build destination, and press **Run** (`⌘R`). If prompted, trust the Mac and enable **Developer Mode** in iPadOS settings.
6. Allow local-network access if you plan to transfer files using Wi-Fi.

You are installing from source; there is **no prebuilt/signed IPA** in this repository. The app does not require external Swift packages, a Google account, or OAuth credentials.

> **Data note:** A different bundle identifier installs as a different app. Installing this public project does not automatically import the documents belonging to an older installation. Back up or transfer your PNG files first.

## Quick start

### Try the included examples

Open MaskEditor on your iPad and tap **Load sample images**. The bundled examples are imported into the app's local library. Each example has a source image and a mask:

```text
sample1__IMAGE__photo.png
sample1__MASK__mask.png
sample2__IMAGE__photo.png
sample2__MASK__mask.png
```

### Import your own IMAGE/MASK files

MaskEditor matches PNG pairs by the **entire filename prefix before** `__IMAGE__` and `__MASK__`, inside the same directory. The remainder of the filename is not part of the matching ID. For example:

```text
field_A_001__IMAGE__photo.png
field_A_001__MASK__object_01.png
field_A_002__IMAGE__photo.png
field_A_002__MASK__object_01.png
```

One source image may have multiple mask files. IMAGE and MASK must have identical dimensions. Files are presented in natural filename order, and subfolders are supported.

**Option A — Wi-Fi transfer from Mac or Windows:**

1. Connect the iPad and computer to the same local Wi-Fi network.
2. In MaskEditor, tap **Wi-Fi transfer**. Keep the transfer panel open on the iPad.
3. On the computer, open the `http://...:8765` address shown on the iPad in a desktop browser.
4. Enter the six-digit PIN displayed in the app.
5. Upload individual PNG files or choose a folder. Wait for uploads to finish, then tap **Done** on the iPad.
6. After editing, reopen Wi-Fi transfer and download individual PNGs or ZIP archives containing only MASK files or all IMAGE/MASK files.

No editing occurs in the computer browser: it is a **file-transfer page**. The editor runs on the iPad and works offline after importing.

**Option B — local folder:** Select **Open local folder** and choose a folder made available through the iPadOS Files picker. Availability depends on the file provider.

### Edit a mask

- **Apple Pencil:** draw with the **Brush** (white / foreground) or **Eraser** (black / background).
- **Fingers:** pan and pinch to zoom. Optional finger drawing is available for testing without Apple Pencil.
- **Hover preview:** shows brush/eraser size before contact on iPad models supporting Apple Pencil Hover.
- **Display:** switch between RGB, mask-only, and colored overlay; adjust opacity, brush size, and pixel grid.
- **Navigation:** use the arrows or file list to move between pairs; use Undo/Redo as needed.
- **Save:** tap **Save**. MaskEditor overwrites the existing MASK PNG in its source location on the iPad while keeping the original filename and image dimensions. Save before switching files. Use **Save and Next** for a faster review workflow.

Mask edits are pixel-based; PNG output is lossless. This is intended for black/white or grayscale masks, not multicolor class-label maps.

## Local-network security and limits

The transfer page runs over **HTTP (not HTTPS)** and is intended **only for trusted local networks**. Do not forward port 8765 to the internet or use it on untrusted/public Wi-Fi. A new PIN is generated when the server starts, and the server stops when the transfer panel closes or the app enters the background.

Individual uploaded PNGs are limited to **150 MB**. ZIP exports are divided into batches for large libraries. The app does **not** automatically update files on the computer; replace any computer-side originals manually after downloading edited masks. Uploading an existing relative path into the iPad library replaces the on-device file.

## Project structure

```text
MaskEditor.xcodeproj/          Xcode project and shared scheme
MaskEditor/Sources/           Swift, C PNG codec, Metal shaders
MaskEditor/Web/               Browser-based local transfer page
MaskEditor/Samples/           Two included RGB/MASK demo pairs
MaskEditor/Assets.xcassets/   App icon and assets
tests/                         Lightweight source-level tests
```

## Created with ChatGPT

MaskEditor was created with the assistance of **ChatGPT by OpenAI**. The project is provided as source code for review, modification, and personal installation using Xcode.

## License

The application source code and documentation are provided under the [MIT License](LICENSE). The bundled demonstration PNG images are provided as examples and are **not covered by the source-code license**.
