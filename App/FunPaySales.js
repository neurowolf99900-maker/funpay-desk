// Runs inside WebKit on FunPay. Session cookies stay inside WebKit.
if (location.origin !== "https://funpay.com") return "sign_in";

const formatter = new Intl.DateTimeFormat("sv-SE", {
    timeZone: "Europe/Moscow", year: "numeric", month: "2-digit", day: "2-digit"
});
const now = new Date();
const dayAt = offset => formatter.format(new Date(now.getTime() + offset * 86400000));
const today = dayAt(0);
const historyDays = 365;
const cutoff = dayAt(1 - historyDays);
const year = Number(today.slice(0, 4));
const months = [
    /^(jan|янв|січ)/i, /^(feb|фев|лют)/i, /^(mar|мар|бер)/i,
    /^(apr|апр|кві)/i, /^(may|ма[йя]|тра)/i, /^(jun|июн|чер)/i,
    /^(jul|июл|лип)/i, /^(aug|авг|сер)/i, /^(sep|сен|вер)/i,
    /^(oct|окт|жов)/i, /^(nov|ноя|лис)/i, /^(dec|дек|гру)/i
];

function parseDay(raw) {
    const text = raw.trim().toLowerCase();
    if (/^(сегодня|сьогодні|today)\b/i.test(text) || /^(сегодня|сьогодні)(?:[,\s]|$)/i.test(text)) return today;
    if (/^(вчера|вчора|yesterday)(?:[,\s]|$)/i.test(text)) return dayAt(-1);
    const iso = text.match(/\b(\d{4})-(\d{2})-(\d{2})\b/);
    if (iso) return iso[0];
    const numeric = text.match(/\b(\d{1,2})\.(\d{1,2})\.(\d{4})\b/);
    if (numeric) return `${numeric[3]}-${numeric[2].padStart(2, "0")}-${numeric[1].padStart(2, "0")}`;
    const named = text.match(/(\d{1,2})\s+([a-zа-яіїєё]+)(?:\s+(\d{4}))?/iu);
    const reverse = text.match(/([a-z]+)\s+(\d{1,2})(?:,?\s+(\d{4}))?/i);
    const parts = named ? [named[1], named[2], named[3]] : reverse ? [reverse[2], reverse[1], reverse[3]] : null;
    if (!parts) return null;
    const month = months.findIndex(pattern => pattern.test(parts[1])) + 1;
    if (!month || Number(parts[0]) > 31 || Number(parts[0]) < 1) return null;
    const suffix = `-${String(month).padStart(2, "0")}-${parts[0].padStart(2, "0")}`;
    const candidate = `${parts[2] || year}${suffix}`;
    return !parts[2] && candidate > today ? `${year - 1}${suffix}` : candidate;
}

function money(raw) {
    const match = raw.trim().match(/^([\d.,\s]+)\s*(₽|€|\$|RUB|EUR|USD|₴|UAH)$/i);
    if (!match) return null;
    const value = Number(match[1].replace(/\s/g, "").replace(",", "."));
    const currency = ({ "₽": "RUB", "$": "USD", "€": "EUR", "₴": "UAH" })[match[2]] || match[2].toUpperCase();
    return Number.isFinite(value) ? { value, currency } : null;
}

const fetchPage = async (path, body) => {
    const options = { credentials: "same-origin", cache: "no-store", signal: AbortSignal.timeout(10000) };
    if (body) { options.method = "POST"; options.body = body; }
    const response = await fetch(path, options);
    if (response.status === 429) return "rate_limit";
    if (!response.ok) throw Error("FunPay page unavailable");
    return new DOMParser().parseFromString(await response.text(), "text/html");
};
const text = (element, selector) => element.querySelector(selector)?.textContent?.trim() || "";
const page = await fetchPage("/orders/trade");
if (page === "rate_limit") return page;
if (!page.querySelector(".user-link-name")) return "sign_in";
const heading = text(page, "h1.page-header").toLowerCase();
if (!["мои продажи", "my sales", "мої продажі"].some(label => heading === label || heading.startsWith(label + " ") || heading.startsWith(label + "\n"))) {
    throw Error("Sales page unavailable");
}

const balance = money(text(page, ".badge-balance"));
let sellerID = null;
try {
    const raw = JSON.parse(page.body?.getAttribute("data-app-data") || "{}").userId;
    if (/^\d+$/.test(String(raw))) sellerID = String(raw);
} catch { /* The sales still work if FunPay changes the profile metadata. */ }
const orders = new Map();
let current = page;
let cursor = null;
let complete = false;
let skipped = false;
for (let index = 0; index < 16; index++) {
    let older = false;
    for (const row of current.querySelectorAll("a.tc-item")) {
        const day = parseDay(text(row, ".tc-date-time"));
        if (!day) { skipped = true; continue; }
        if (day < cutoff) { older = true; continue; }
        const id = text(row, ".tc-order").replace(/^#/, "");
        const cost = money(text(row, ".tc-price"));
        if (!/^[A-Z0-9]{8}$/.test(id) || !cost) { skipped = true; continue; }
        const label = text(row, ".tc-status").toLowerCase();
        let status;
        if (/спор|диспут|disput/.test(label)) status = "DISPUTED";
        else if (/не оплачен|не сплачено|unpaid/.test(label)) status = "UNPAID";
        else if (/частичн|частков|partial/.test(label) && /возврат|повернен|refund/.test(label)) status = "PARTIALLY_REFUNDED";
        else status = row.classList.contains("warning") ? "REFUNDED" : row.classList.contains("info") ? "PAID" : "CLOSED";
        const title = text(row, ".order-desc div").split(/, [^,]+, [\d ]+ шт\./)[0].slice(0, 120)
            || text(row, ".text-muted") || "Заказ FunPay";
        const buyer = text(row, ".media-user-name span").slice(0, 100) || null;
        orders.set(id, { id, day, status, title, price: cost.value, currency: cost.currency, buyer });
    }
    const next = current.querySelector('input[name="continue"]')?.value;
    if (!next || older) { complete = !skipped; break; }
    if (next === cursor || index === 15) break;
    cursor = next;
    try {
        current = await fetchPage("/orders/trade", new URLSearchParams({ continue: cursor }));
        if (current === "rate_limit") break;
    } catch { break; }
}

return JSON.stringify({
    as_of: today, updated_at: now.toISOString().replace(/\.\d{3}Z$/, "Z"), complete,
    balance: balance?.value ?? null, balance_currency: balance?.currency ?? null,
    history_days: historyDays, seller_id: sellerID, orders: Array.from(orders.values())
});
