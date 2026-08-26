# Revit to SketchUp Bridge

[![Revit Version](https://img.shields.io/badge/Revit-2021%20--%202027%2B-blue.svg)](https://www.autodesk.com/products/revit/overview)
[![SketchUp Compatible](https://img.shields.io/badge/SketchUp-2017%20--%202026%2B-red.svg)](https://www.sketchup.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows-lightgray.svg)]()

> Seamlessly export 3D geometry and BIM metadata from Autodesk Revit to Trimble SketchUp using an efficient, lightweight JSON-based workflow.

---

## 🌟 Key Features

* 🚀 **One-Click Installation**: Automated installer script detects your installed Revit version(s), builds the C# add-in, and deploys it automatically—no Visual Studio required.
* 🎯 **Smart Geometry Export**: Exports selected elements or all visible 3D geometry in the active view. Smooth cylindrical faces (walls, columns, pipes) are rebuilt as quad strips with softened/smoothed edges in SketchUp.
* 📋 **BIM Parameters & Metadata**: Exports full element parameters (Element ID, Category, Family, Type, Level, Mark, Comments, Dimensions, Volume, Area, and custom parameters). Parameters populate SketchUp's native **Component Options** UI and custom `RevitBIM` attribute dictionary.
* 🏷️ **Clean Tag & Level Organization**: Elements in SketchUp are automatically organized into Tags based on Revit categories (e.g., `Revit - Walls`, `Revit - Doors`). Supports optional top-level floor level grouping (`Level: Level 1`) in Outliner.
* ⚙️ **Configurable Import Options**: User-friendly prompt before importing to toggle Level Grouping, BIM Attribute import, and Coplanar Edge Softening.
* 🎨 **Material & Color Preservation**: Reads per-face colors and materials directly from Revit families, types, and subcategories.
* 📊 **Responsive Progress Bar & Non-Blocking Parsing**: Features a modern HTML progress modal (`UI::HtmlDialog`) and background batch processing in SketchUp to import large models smoothly without UI freezing ("Not Responding"). Includes one-click import cancellation and clean information dialogs.
* 📋 **Revit BIM Elements Master Table**: Includes a full interactive schedule window (**Extensions > Revit BIM Elements Master Table**) listing all imported BIM elements. Features Category & Level filtering, instant parameter search, expandable attribute detail drawers, 3D viewport object selection & zoom (`[🔍 Select]`), and CSV schedule export (`[📥 Export to CSV]`).
* 🔄 **Broad Revit Compatibility**: Works across Revit 2021, 2022, 2023, 2024, 2025, 2026, and 2027+.

---

## 🔄 Workflow Overview

```text
  ┌─────────────────┐       Export        ┌──────────────────┐       Import        ┌──────────────────┐
  │   Revit Model   │  ────────────────>  │  .json Data File │  ────────────────>  │  SketchUp Model  │
  └─────────────────┘                     └──────────────────┘                     └──────────────────┘
```

---

## 💻 Requirements & Compatibility

| Software | Supported Versions | Notes |
|---|---|---|
| **Autodesk Revit** | 2021, 2022, 2023, 2024, 2025, 2026, 2027+ | All 64-bit editions |
| **Trimble SketchUp** | 2017 or newer | Pro, Studio, or Desktop |
| **Operating System** | Windows 10 / 11 (64-bit) | Zero dependencies required (Instant 1-Click Install) |

---

## 📦 Installation Guide

### 1. Install the Revit Add-in (1-Click, Zero Dependencies)

1. Download or clone this repository.
2. Double-click **`install.bat`**.
   * The installer automatically detects all installed Revit versions on your PC (e.g., Revit 2021–2027+).
   * It deploys the pre-compiled add-in instantly into your Revit Add-ins directory—**no .NET SDK, MSBuild, or Visual Studio installation required**.
   * You can choose a specific version or install to **all detected versions** at once.
3. Launch or restart Revit.
4. A new **SketchUp Bridge** panel will appear under the **Add-Ins** tab.

### 2. Install the SketchUp Extension

1. Open SketchUp.
2. Go to **Window > Extension Manager**.
3. Click **Install Extension** and select **`RevitJsonImporter.rbz`** inside the `SketchUpExtension/` folder.
4. New menu items will appear under **Extensions > Import from Revit (JSON)**, **Extensions > Inspect Revit BIM Parameters**, and **Extensions > Revit BIM Elements Master Table**.

---

## 🚀 How to Use

| In Revit | In SketchUp |
|---|---|
| 1. Open your 3D view and select specific elements (or leave unselected to export all visible 3D geometry). | 1. Open SketchUp and navigate to **Extensions > Import from Revit (JSON)**. |
| 2. Click **Export RVT to JSON** on the **SketchUp Bridge** panel (*Add-Ins* tab). | 2. Configure import options (Group by Level, Import BIM Attributes, Soften Edges) in the options dialog. |
| 3. Choose a destination folder and save the `.json` file. | 3. Select the `.json` file exported from Revit. |
| | 4. Inspect BIM attributes via **Window > Component Options**, right-click an element (**Inspect Revit BIM Parameters**), or open **Extensions > Revit BIM Elements Master Table** for a full interactive schedule & CSV export. |

---

## 📁 Repository Structure

```text
revit-to-sketchup-bridge/
├── install.bat                      # One-click installer launcher
├── uninstall.bat                    # One-click uninstaller launcher
├── install-revit-addin.ps1          # PowerShell deployment script (Prebuilt-first)
├── uninstall-revit-addin.ps1        # PowerShell removal script
├── RevitAddin/                      # C# Revit Add-in source & prebuilt binaries
│   ├── Prebuilt/                    # Pre-compiled zero-dependency binaries
│   │   ├── net48/                   # For Revit 2021 - 2024 (.NET Framework 4.8)
│   │   └── net8.0/                  # For Revit 2025 - 2027+ (.NET 8.0)
│   ├── icon/                        # Add-in ribbon icons (16x16, 32x32)
│   ├── App.cs                       # UI ribbon initialization
│   ├── ExportCommand.cs             # Geometry & BIM parameter extraction
│   ├── JsonWriter.cs                # JSON serializer
│   ├── RevitToSketchUpExporter.addin# Add-in manifest
│   └── RevitToSketchUpExporter.csproj # Multi-target build project
└── SketchUpExtension/               # Ruby SketchUp extension package
    ├── RevitJsonImporter.rbz        # Pre-packaged SketchUp extension
    ├── revit_importer_extension.rb  # Extension loader
    └── revit_importer/              # Importer logic & BIM inspector
```

---

## ⚠️ Known Limitations

* **Static Geometry**: Exported models are transferred as static polygonal faces rather than parametric Revit families.
* **Large Models**: For complex projects with tens of thousands of elements, exporting selected elements or section-boxed views is recommended for optimal performance.
* **Colors & Materials**: Materials are resolved per-face. Elements without assigned materials receive a neutral gray fallback color (`RGB 200, 200, 200`).

---

## 📄 License & Copyright

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

This project is open-source software distributed under the terms of the **[MIT License](LICENSE)**.

```text
Copyright (c) 2026 Arman Arisman
```

You are free to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of this software for both commercial and non-commercial purposes. See the [`LICENSE`](LICENSE) file for complete details.
