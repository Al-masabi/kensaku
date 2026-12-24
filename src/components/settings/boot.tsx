import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { useTranslation } from "react-i18next";
import { Check, Copy } from "lucide-react";
import { BootReport, bootSteps, bootText } from "../../lib/boot";
import { Card } from "./kit";

/* How long the last start took, step by step. Shown without running the
   checks: the numbers are already there and cost nothing to read. */
export function BootTimings() {
  const { t } = useTranslation("settings");
  const [report, setReport] = useState<BootReport | null>(null);
  const [copied, setCopied] = useState(false);

  useEffect(() => {
    invoke<BootReport>("get_boot_report")
      .then(setReport)
      .catch(() => undefined);
  }, []);

  if (!report || report.marks.length === 0) return null;

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(bootText(report, navigator.userAgent));
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1500);
    } catch (err) {
      console.error("Copy failed:", err);
    }
  };

  return (
    <Card title={t("boot.title")}>
      <div className="flex items-center justify-between gap-3 border-b border-line bg-accent-soft px-4 py-2.5">
        <p className="text-[12px] text-muted">
          {t("boot.sizes", { files: report.files, folders: report.folders, units: report.semantic_units })}
        </p>
        <button
          type="button"
          onClick={copy}
          className="btn btn-secondary h-8 shrink-0 px-3 text-[12px]"
        >
          {copied ? <Check className="h-3 w-3 text-accent" /> : <Copy className="h-3 w-3" />}
          {t("boot.copy")}
        </button>
      </div>
      {bootSteps(report.marks).map((step) => (
        <div
          key={step.name}
          className="flex items-baseline gap-3 border-b border-line px-4 py-2 text-[12px] last:border-b-0"
        >
          <span
            className={`min-w-0 flex-1 select-text ${step.slowest ? "font-medium text-warning" : "text-fg"}`}
          >
            {step.name}
          </span>
          <span className="shrink-0 select-text font-mono text-[11px] text-subtle">
            +{step.took_ms}
          </span>
          <span className="w-16 shrink-0 select-text text-right font-mono text-[11px] text-muted">
            {step.at_ms} ms
          </span>
        </div>
      ))}
    </Card>
  );
}
