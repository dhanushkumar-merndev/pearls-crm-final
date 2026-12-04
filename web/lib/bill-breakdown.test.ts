import { describe, expect, it } from "vitest";
import { billBreakdown, type BreakdownLine } from "./bill-breakdown";

const line = (category: string | null, rate: number, taxable: number, gst: number, total: number): BreakdownLine => ({
  category,
  gst_rate_bp: rate,
  taxable_paise: taxable,
  cgst_paise: gst / 2,
  sgst_paise: gst / 2,
  total_paise: total,
});

describe("bill breakdown", () => {
  const items = [
    line("Room", 0, 300000, 0, 300000),
    line("Pharmacy", 1200, 10000, 1200, 11200),
    line("Room", 0, 150000, 0, 150000),
    line(null, 500, 20000, 1000, 21000),
    line("Pharmacy", 500, 4000, 200, 4200),
  ];

  it("a final bill groups by category in first-seen order, with subtotals; no category is 'Other'", () => {
    const { groups } = billBreakdown(items, { grouped: true, otherLabel: "Other" });
    expect(groups.map((g) => [g.name, g.items.length, g.total_paise])).toEqual([
      ["Room", 2, 450000],
      ["Pharmacy", 2, 15400],
      ["Other", 1, 21000],
    ]);
    // Subtotals add up to the lines.
    expect(groups.reduce((s, g) => s + g.total_paise, 0)).toBe(items.reduce((s, i) => s + i.total_paise, 0));
  });

  it("other bills are one ungrouped group", () => {
    const { groups } = billBreakdown(items, { grouped: false, otherLabel: "Other" });
    expect(groups).toHaveLength(1);
    expect(groups[0]?.name).toBe("");
    expect(groups[0]?.items).toHaveLength(5);
  });

  it("GST by rate, lowest first, tax-free lines left out", () => {
    const { byRate } = billBreakdown(items, { grouped: true, otherLabel: "Other" });
    expect(byRate).toEqual([
      { rate_bp: 500, taxable_paise: 24000, cgst_paise: 600, sgst_paise: 600 },
      { rate_bp: 1200, taxable_paise: 10000, cgst_paise: 600, sgst_paise: 600 },
    ]);
  });

  it("an empty bill has no groups and no GST rows", () => {
    expect(billBreakdown([], { grouped: true, otherLabel: "Other" })).toEqual({ groups: [], byRate: [], byHsn: [] });
  });

  it("GST by HSN code and rate (owner 04/12/2026: a professional pharmacy tax invoice)", () => {
    const lines = [
      { category: null, hsn_sac: "30049099", gst_rate_bp: 1200, taxable_paise: 10000, cgst_paise: 600, sgst_paise: 600, total_paise: 11200 },
      { category: null, hsn_sac: "30049099", gst_rate_bp: 1200, taxable_paise: 5000, cgst_paise: 300, sgst_paise: 300, total_paise: 5600 },
      { category: null, hsn_sac: "30049099", gst_rate_bp: 500, taxable_paise: 2000, cgst_paise: 50, sgst_paise: 50, total_paise: 2100 },
      { category: null, hsn_sac: null, gst_rate_bp: 1200, taxable_paise: 1000, cgst_paise: 60, sgst_paise: 60, total_paise: 1120 },
      { category: null, hsn_sac: "90183990", gst_rate_bp: 0, taxable_paise: 3000, cgst_paise: 0, sgst_paise: 0, total_paise: 3000 },
    ];
    expect(billBreakdown(lines, { grouped: false, otherLabel: "Other" }).byHsn).toEqual([
      { hsn_sac: "", rate_bp: 1200, taxable_paise: 1000, cgst_paise: 60, sgst_paise: 60 },
      { hsn_sac: "30049099", rate_bp: 500, taxable_paise: 2000, cgst_paise: 50, sgst_paise: 50 },
      { hsn_sac: "30049099", rate_bp: 1200, taxable_paise: 15000, cgst_paise: 900, sgst_paise: 900 },
    ]);
  });
});
