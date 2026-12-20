"""Simplified ZPL label renderer for CHKPS delivery labels.

Label content: customer name, ship-to address, delivery date, order contents.
No scale/weight, no logos/graphics.
"""
def render_label(order_no, customer_name, ship_to_address, delivery_date, lines):
    """lines: list of (sku, qty) tuples."""
    zpl = "^XA\n"
    zpl += "^CF0,40\n"
    zpl += "^FO30,30^FDCHKPS 3PL^FS\n"
    zpl += "^CF0,30\n"
    zpl += f"^FO30,80^FDOrder: {order_no}^FS\n"
    zpl += f"^FO30,120^FDTo: {customer_name}^FS\n"
    # address (wrap roughly)
    y = 160
    for chunk in _wrap(ship_to_address, 40):
        zpl += f"^FO30,{y}^FD{chunk}^FS\n"
        y += 30
    zpl += f"^FO30,{y+10}^FDDelivery: {delivery_date}^FS\n"
    y += 50
    zpl += f"^FO30,{y}^FDContents:^FS\n"
    y += 30
    for sku, qty in lines:
        zpl += f"^FO30,{y}^FD{sku} x{qty}^FS\n"
        y += 30
    zpl += "^XZ\n"
    return zpl

def _wrap(text, width):
    text = text or ''
    out = []
    for line in text.split('\n'):
        while len(line) > width:
            out.append(line[:width])
            line = line[width:]
        out.append(line)
    return out if out else ['']