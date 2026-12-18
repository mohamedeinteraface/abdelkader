export const money = value => `${Number(value || 0).toLocaleString('fr-MA', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} د.م`;
export const date = value => value ? new Date(value).toLocaleDateString('fr-MA') : '—';
export const dateTime = value => value ? new Date(value).toLocaleString('fr-MA') : '—';
export const today = () => new Date().toISOString().slice(0, 10);
export const csvCell = value => `"${String(value ?? '').replaceAll('"', '""')}"`;
