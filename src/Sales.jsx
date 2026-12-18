import React, { useEffect, useMemo, useState } from 'react';

const money = n => `${Number(n || 0).toFixed(2)} د.م`;
const today = () => new Date().toISOString().slice(0, 10);

export default function Sales({ sb, products = [], onSaved, onMessage }) {
  const [mode, setMode] = useState('itemized');
  const [cart, setCart] = useState([]);
  const [productId, setProductId] = useState('');
  const [quantity, setQuantity] = useState('1');
  const [unitPrice, setUnitPrice] = useState('');
  const [amount, setAmount] = useState('');
  const [saleDate, setSaleDate] = useState(today());
  const [payment, setPayment] = useState('cash');
  const [note, setNote] = useState('');
  const [sales, setSales] = useState([]);
  const [busy, setBusy] = useState(false);

  const selectedProduct = products.find(p => p.id === productId);
  const total = useMemo(() => cart.reduce((s, item) => s + item.quantity * item.unit_sale_price, 0), [cart]);

  async function loadSales() {
    const { data, error } = await sb.from('sales').select('*').order('sale_date', { ascending: false }).limit(100);
    if (error) { onMessage?.(`تعذر تحميل المبيعات: ${error.message}`); return; }
    setSales(data || []);
  }

  useEffect(() => { loadSales(); }, []);

  function addToCart() {
    const q = Number(quantity), price = Number(unitPrice);
    if (!selectedProduct) return onMessage?.('اختار المنتوج أولاً');
    if (!Number.isFinite(q) || q <= 0 || !Number.isFinite(price) || price < 0) return onMessage?.('راجع الكمية والثمن');
    const already = cart.filter(x => x.product_id === productId).reduce((s, x) => s + x.quantity, 0);
    if (q + already > Number(selectedProduct.stock_total || 0)) return onMessage?.('الكمية أكبر من المخزون المتوفر');
    setCart(old => {
      const existing = old.find(x => x.product_id === productId);
      if (existing) return old.map(x => x.product_id === productId ? { ...x, quantity: x.quantity + q, unit_sale_price: price } : x);
      return [...old, { product_id: productId, name: selectedProduct.name, quantity: q, unit_sale_price: price }];
    });
    setProductId(''); setQuantity('1'); setUnitPrice('');
  }

  async function saveSale(e) {
    e.preventDefault();
    if (busy) return;
    if (mode === 'itemized' && cart.length === 0) return onMessage?.('زيد منتوج واحد على الأقل');
    if (mode === 'daily_total' && (!Number.isFinite(Number(amount)) || Number(amount) <= 0)) return onMessage?.('دخل مجموعاً صحيحاً أكبر من صفر');
    setBusy(true);
    try {
      let result;
      if (mode === 'itemized') {
        result = await sb.rpc('admin_record_sale', {
          p_items: cart.map(({ product_id, quantity, unit_sale_price }) => ({ product_id, quantity, unit_sale_price })),
          p_payment_method: payment,
          p_note: note.trim() || null
        });
      } else {
        result = await sb.rpc('admin_record_daily_sales', {
          p_amount: Number(amount), p_sale_date: saleDate, p_payment_method: payment, p_note: note.trim() || null
        });
      }
      if (result.error) throw result.error;
      onMessage?.('تسجلات المبيعات بنجاح');
      setCart([]); setAmount(''); setNote(''); setPayment('cash');
      await loadSales();
      onSaved?.();
    } catch (err) {
      onMessage?.(`ما تسجلاتش العملية: ${err.message || 'خطأ غير معروف'}`);
    } finally { setBusy(false); }
  }

  return <>
    <section className="panel">
      <div className="heading"><h2>تسجيل المبيعات</h2><div className="sales-switch">
        <button type="button" className={mode === 'itemized' ? 'primary' : ''} onClick={() => setMode('itemized')}>بيع بالمنتجات</button>
        <button type="button" className={mode === 'daily_total' ? 'primary' : ''} onClick={() => setMode('daily_total')}>مجموع يومي</button>
      </div></div>
      <p className="sales-hint">اختار طريقة واحدة لكل عملية: البيع بالمنتجات كيخصم المخزون FIFO، أما المجموع اليومي كيسجل المداخيل فقط وما كيبدلش الكميات.</p>
      <form onSubmit={saveSale}>
        {mode === 'itemized' ? <>
          <div className="sales-entry">
            <label>المنتوج<select value={productId} onChange={e => { const id = e.target.value; setProductId(id); const p = products.find(x => x.id === id); setUnitPrice(p ? String(p.sale_price ?? '') : ''); }}>
              <option value="">اختار منتوج</option>{products.map(p => <option key={p.id} value={p.id}>{p.name} — المتوفر: {p.stock_total || 0}</option>)}
            </select></label>
            <label>الكمية<input type="number" min="0.001" step="0.001" value={quantity} onChange={e => setQuantity(e.target.value)} /></label>
            <label>ثمن الوحدة<input type="number" min="0" step="0.01" value={unitPrice} onChange={e => setUnitPrice(e.target.value)} /></label>
            <button type="button" onClick={addToCart}>إضافة للسلة</button>
          </div>
          <div className="table"><table><thead><tr><th>المنتوج</th><th>الكمية</th><th>ثمن الوحدة</th><th>المجموع</th><th></th></tr></thead><tbody>
            {cart.map(item => <tr key={item.product_id}><td>{item.name}</td><td>{item.quantity}</td><td>{money(item.unit_sale_price)}</td><td>{money(item.quantity * item.unit_sale_price)}</td><td><button type="button" className="mini danger" onClick={() => setCart(old => old.filter(x => x.product_id !== item.product_id))}>حذف</button></td></tr>)}
          </tbody></table></div>
          <div className="sales-total">مجموع البيع: <strong>{money(total)}</strong></div>
        </> : <div className="sales-entry">
          <label>مجموع المبيعات (د.م)<input type="number" min="0.01" step="0.01" value={amount} onChange={e => setAmount(e.target.value)} /></label>
          <label>تاريخ المبيعات<input type="date" value={saleDate} onChange={e => setSaleDate(e.target.value)} /></label>
        </div>}
        <div className="sales-entry sales-meta">
          <label>طريقة الأداء<select value={payment} onChange={e => setPayment(e.target.value)}><option value="cash">نقداً</option><option value="card">بطاقة</option><option value="other">أخرى</option><option value="mixed">مختلط</option></select></label>
          <label>ملاحظة<input value={note} onChange={e => setNote(e.target.value)} placeholder="اختياري" /></label>
          <button className="primary" disabled={busy}>{busy ? 'جارٍ التسجيل...' : 'تأكيد وتسجيل'}</button>
        </div>
      </form>
    </section>
    <section className="panel">
      <div className="heading"><h2>آخر المبيعات</h2><button type="button" onClick={loadSales}>تحديث</button></div>
      <div className="table"><table><thead><tr><th>التاريخ</th><th>النوع</th><th>المبلغ</th><th>التكلفة المسجلة</th><th>طريقة الأداء</th><th>ملاحظة</th></tr></thead><tbody>
        {sales.map(s => <tr key={s.id}><td>{new Date(s.sale_date).toLocaleString('fr-MA')}</td><td>{s.sale_mode === 'itemized' ? 'بيع مفصل' : 'مجموع يومي'}</td><td>{money(s.gross_total)}</td><td>{money(s.cost_total)}</td><td>{{cash:'نقداً',card:'بطاقة',other:'أخرى',mixed:'مختلط'}[s.payment_method] || s.payment_method}</td><td>{s.note || '—'}</td></tr>)}
      </tbody></table>{sales.length === 0 && <p>مازال ما تسجلات حتى عملية بيع.</p>}</div>
    </section>
  </>;
}
