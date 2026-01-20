# EDI Scanner Web Debug Tool

A web-based debug tool for testing and exploring EDI 832 file parsing with the `edi_scanner` gem.

## Features

- **Auto-Detect Mode**: Upload an EDI file and automatically detect the configuration based on present segments and qualifiers
- **Custom Config Mode**: Specify your own field mappings and separators
- **Results View**: Table display of parsed items with CSV export
- **Error Reporting**: Detailed error information with line numbers
- **Configuration Display**: See detected vs. used configuration

## Setup

```bash
cd web
bundle install
```

## Running

```bash
# Development (with auto-reload)
bundle exec puma -p 9292

# Or using rackup
bundle exec rackup -p 9292
```

Then open http://localhost:9292 in your browser.

## Usage

### Auto-Detect Mode

1. Click the "Auto-Detect" tab
2. Upload an EDI 832 file
3. Click "Analyze & Parse"
4. View the results and detected configuration

### Custom Config Mode

1. Click the "Custom Config" tab
2. Upload an EDI file
3. Configure separators (defaults: `~` for segment, `*` for element)
4. Enable/disable fields and set qualifiers:
   - **SKU**: LIN segment qualifier (e.g., VC, VN)
   - **NDC**: LIN segment qualifier (e.g., ND, N4)
   - **UPC**: LIN segment qualifier (e.g., UP, UI)
   - **Name**: From PID segment position 5
   - **Pack Info**: Size and unit from PO4 segment
   - **Price**: CTP segment with qualifier (e.g., INV, NET, AWP)
   - **Expiration**: DTM segment with qualifier (e.g., 093)
5. Click "Parse File"
6. View the results

## EDI 832 Quick Reference

### Common LIN Qualifiers
- `VC` - Vendor Catalog (SKU)
- `VN` - Vendor Number
- `ND` / `N4` - NDC (National Drug Code)
- `UP` / `UI` - UPC
- `EN` - GTIN/EAN

### Common Price Qualifiers (CTP)
- `INV` - Invoice Price
- `NET` - Net Price
- `AWP` - Average Wholesale Price
- `WAC` - Wholesale Acquisition Cost
- `MSR` - MSRP

### Common Date Qualifiers (DTM)
- `007` - Effective Date
- `092` - Sale Start Date
- `093` - Expiration Date
- `094` - Available Date
