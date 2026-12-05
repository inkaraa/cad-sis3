// Browser side of SIS 2: POST an order (202 + orderId), then poll GET /orders/{id} until the workflow finishes.
const API = window.SIS2_CONFIG.apiUrl;
const rows = document.getElementById('orders');
document.getElementById('api').textContent = 'API: ' + API;

const FINAL = ['CONFIRMED', 'DECLINED', 'REJECTED', 'OUT_OF_STOCK', 'FAILED'];

function row(orderId, item, qty) {
  const tr = document.createElement('tr');
  tr.innerHTML = `<td class="id">${orderId.slice(0, 8)}…</td><td>${item}</td><td>${qty}</td>` +
                 `<td class="total">–</td><td class="status pending">PENDING</td>`;
  rows.prepend(tr);
  return tr;
}

function show(tr, order) {
  const s = tr.querySelector('.status');
  s.textContent = order.status + (order.reason ? ' — ' + order.reason : '');
  s.className = 'status ' + order.status.toLowerCase();
  if (order.total !== undefined) tr.querySelector('.total').textContent = order.total.toLocaleString('ru-RU') + ' ₸';
}

async function poll(tr, orderId) {
  for (let i = 0; i < 30; i++) {
    await new Promise(r => setTimeout(r, 1000));
    const res = await fetch(`${API}/orders/${orderId}`);
    if (!res.ok) continue;
    const order = await res.json();
    show(tr, order);
    if (FINAL.includes(order.status)) return;
  }
}

document.getElementById('order-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const form = new FormData(e.target);
  // The browser creates the orderId: a double click or a retry sends the same id = one order.
  const order = { orderId: crypto.randomUUID(), item: form.get('item'), qty: Number(form.get('qty')) };
  const tr = row(order.orderId, order.item, order.qty);
  try {
    const res = await fetch(`${API}/orders`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(order),
    });
    const body = await res.json();
    if (res.status >= 400) {
      show(tr, { status: 'REJECTED', reason: (body.details || [body.error]).join('; ') });
      return;
    }
    poll(tr, order.orderId);
  } catch (err) {
    show(tr, { status: 'FAILED', reason: String(err) });
  }
});
