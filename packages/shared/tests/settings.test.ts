import { describe, expect, it } from "vitest";
import { readSettings, validateSettings } from "../src/settings";

describe("settings", () => {
  it("fills defaults for a missing section (PLAN.md A2)", () => {
    const a = readSettings("appointments", null);
    expect(a.slot_minutes).toBe(15);
    expect(a.capacity_per_slot).toBe(3);
    expect(a.working_days).toEqual([1, 2, 3, 4, 5, 6]);
    expect(readSettings("billing", {}).receptionist_max_discount_bp).toBe(2000);
    expect(readSettings("billing", {}).bargain_discount_bp).toBe(500);
  });

  it("keeps stored values and fills only what is missing", () => {
    expect(readSettings("appointments", { capacity_per_slot: 5 }).capacity_per_slot).toBe(5);
    expect(readSettings("appointments", { capacity_per_slot: 5 }).slot_minutes).toBe(15);
  });

  it("refuses bad values and names the field", () => {
    expect(validateSettings("appointments", { capacity_per_slot: 0 })).toEqual({ ok: false, field: "capacity_per_slot" });
    expect(validateSettings("appointments", { day_start: "20:00", day_end: "10:00" })).toEqual({ ok: false, field: "day_end" });
    expect(validateSettings("security", { idle_logout_minutes: 9999 })).toEqual({ ok: false, field: "idle_logout_minutes" });
    expect(validateSettings("billing", { ip_number_mode: "whatever" })).toEqual({ ok: false, field: "ip_number_mode" });
  });

  it("appointments: auto-cancel 12 h before by default, always after the reminder", () => {
    expect(readSettings("appointments", {}).auto_cancel_hours_before).toBe(12);
    expect(validateSettings("appointments", { auto_cancel_hours_before: 0 }).ok).toBe(true);
    expect(validateSettings("appointments", { reminder_hours_before: 24, auto_cancel_hours_before: 24 })).toEqual({
      ok: false,
      field: "auto_cancel_hours_before",
    });
    expect(validateSettings("appointments", { reminder_hours_before: 0, auto_cancel_hours_before: 12 }).ok).toBe(true);
    expect(validateSettings("appointments", { auto_cancel_hours_before: 73 })).toEqual({ ok: false, field: "auto_cancel_hours_before" });
  });

  it("appointments: second reminder 12 h before by default, after the first; auto-cancel waits for it", () => {
    expect(readSettings("appointments", {}).second_reminder_hours_before).toBe(12);
    // The live clinic's settings (24 / 12) stay valid.
    expect(validateSettings("appointments", { reminder_hours_before: 24, auto_cancel_hours_before: 12 }).ok).toBe(true);
    expect(validateSettings("appointments", { reminder_hours_before: 24, second_reminder_hours_before: 24 })).toEqual({
      ok: false,
      field: "second_reminder_hours_before",
    });
    expect(validateSettings("appointments", { second_reminder_hours_before: 6, auto_cancel_hours_before: 12 })).toEqual({
      ok: false,
      field: "auto_cancel_hours_before",
    });
    expect(validateSettings("appointments", { second_reminder_hours_before: 0, auto_cancel_hours_before: 20 }).ok).toBe(true);
  });

  it("whatsapp: a YES gets a thank-you by default; empty text = the built-in one", () => {
    const s = readSettings("whatsapp", {});
    expect(s.send_confirm_reply).toBe(true);
    expect(s.confirm_reply).toBeNull();
    expect(validateSettings("whatsapp", { confirm_reply: "x".repeat(1001) })).toEqual({ ok: false, field: "confirm_reply" });
  });

  it("sales: recordings upload only when asked, first 10 minutes", () => {
    const s = readSettings("sales", {});
    expect(s.recording_upload_mode).toBe("sync_only");
    expect(s.recording_max_minutes).toBe(10);
    expect(validateSettings("sales", { recording_upload_mode: "everything" })).toEqual({ ok: false, field: "recording_upload_mode" });
    expect(validateSettings("sales", { recording_max_minutes: 0 })).toEqual({ ok: false, field: "recording_max_minutes" });
    expect(validateSettings("sales", { recording_upload_mode: "all_calls", recording_max_minutes: 60 }).ok).toBe(true);
  });

  it("whatsapp: off until switched on, quiet hours 21:00–09:00 IST", () => {
    const w = readSettings("whatsapp", {});
    expect(w.enabled).toBe(false);
    expect([w.quiet_start, w.quiet_end]).toEqual(["21:00", "09:00"]);
    expect(w.cost_utility_paise).toBe(12);
    expect(w.stop_reply).toBeNull();
    expect(validateSettings("whatsapp", { quiet_start: "25:00" })).toEqual({ ok: false, field: "quiet_start" });
    expect(validateSettings("whatsapp", { cost_marketing_paise: -1 })).toEqual({ ok: false, field: "cost_marketing_paise" });
    expect(validateSettings("whatsapp", { stop_reply: "x".repeat(1001) })).toEqual({ ok: false, field: "stop_reply" });
    expect(readSettings("whatsapp", {}).templates_enabled).toBe(true);
    expect(readSettings("whatsapp", { templates_enabled: false }).templates_enabled).toBe(false);
    expect(validateSettings("whatsapp", { templates_enabled: "no" })).toEqual({ ok: false, field: "templates_enabled" });
    // Overnight and equal times are both fine (equal = no quiet hours).
    expect(validateSettings("whatsapp", { quiet_start: "09:00", quiet_end: "09:00" }).ok).toBe(true);
  });

  it("wa_bot: off, 5 chats a day, built-in texts; spare list and link checked", () => {
    const b = readSettings("wa_bot", {});
    expect([b.enabled, b.daily_chat_limit, b.products, b.brochure_url, b.intro_text, b.flow_id]).toEqual([false, 5, [], null, null, null]);
    // The tick boxes come from the Treatments page, so the bot can be on with an empty spare list.
    expect(validateSettings("wa_bot", { enabled: true }).ok).toBe(true);
    expect(validateSettings("wa_bot", { enabled: true, products: ["Hair transplant", "Acne care"] }).ok).toBe(true);
    expect(validateSettings("wa_bot", { products: ["Acne", "acne"] })).toEqual({ ok: false, field: "products" });
    expect(validateSettings("wa_bot", { products: ["x".repeat(31)] })).toEqual({ ok: false, field: "products.0" });
    expect(validateSettings("wa_bot", { products: Array.from({ length: 21 }, (_, i) => `T${i}`) })).toEqual({ ok: false, field: "products" });
    expect(validateSettings("wa_bot", { brochure_url: "http://insecure.example/b.pdf" })).toEqual({ ok: false, field: "brochure_url" });
    expect(validateSettings("wa_bot", { brochure_url: "https://example.com/brochure.pdf" }).ok).toBe(true);
    expect(validateSettings("wa_bot", { website_url: "not a link" })).toEqual({ ok: false, field: "website_url" });
    expect(validateSettings("wa_bot", { website_url: "https://example.com" }).ok).toBe(true);
    expect(validateSettings("wa_bot", { daily_chat_limit: 0 })).toEqual({ ok: false, field: "daily_chat_limit" });
    expect(validateSettings("wa_bot", { confirm_button: "x".repeat(21) })).toEqual({ ok: false, field: "confirm_button" });
    // A cleared text box means "use the built-in text".
    const cleared = validateSettings("wa_bot", { intro_text: "   " });
    expect(cleared.ok && cleared.value.intro_text).toBeNull();
  });

  it("storage meter limits and the daily summary's extra addresses", () => {
    expect(readSettings("storage", {})).toEqual({ db_limit_mb: 500, files_limit_gb: 5, monthly_writes_limit: 10000, backup_reminder: true });
    expect(validateSettings("storage", { db_limit_mb: 0 })).toEqual({ ok: false, field: "db_limit_mb" });
    expect(readSettings("notifications", {}).extra_recipients).toEqual([]);
    expect(validateSettings("notifications", { extra_recipients: ["owner@example.com"] }).ok).toBe(true);
    expect(validateSettings("notifications", { extra_recipients: ["not an email"] })).toEqual({ ok: false, field: "extra_recipients.0" });
    expect(validateSettings("notifications", { extra_recipients: Array.from({ length: 6 }, (_, i) => `a${i}@example.com`) }).ok).toBe(false);
  });
});
