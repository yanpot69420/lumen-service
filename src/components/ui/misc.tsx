import type { ReactNode } from "react";
import { Illustration } from "@/components/illustration";
import { cn } from "@/lib/cn";

export function EmptyState({
  icon,
  title,
  hint,
  action,
}: {
  icon?: ReactNode;
  title: string;
  hint?: string;
  action?: ReactNode;
}) {
  return (
    <div className="flex flex-col items-center gap-1.5 rounded-[28px] ui-card px-6 pb-8 pt-7 text-center">
      {icon && <Illustration name="maskot-tidur" className="mb-2 h-[120px] w-auto" />}
      <p className="font-semibold">{title}</p>
      {hint && <p className="max-w-sm text-sm text-slate-500">{hint}</p>}
      {action && <div className="mt-2">{action}</div>}
    </div>
  );
}

export function Kpi({
  label,
  value,
  sub,
  tone = "default",
  className,
}: {
  label: string;
  value: string;
  sub?: string;
  tone?: "default" | "positive" | "negative" | "accent";
  className?: string;
}) {
  return (
    <div
      className={cn(
        "ui-kpi min-w-0 rounded-2xl border border-slate-200 bg-white p-4 shadow-sm",
        className,
      )}
    >
      <p className="text-xs font-medium text-slate-500">{label}</p>
      <p
        className={cn(
          "ui-kpi-value mt-1 break-words text-lg font-bold tabular-nums",
          tone === "positive" && "text-brand-700",
          tone === "negative" && "text-brand-700",
          tone === "accent" && "text-accent-600",
        )}
      >
        {value}
      </p>
      {sub && <p className="mt-0.5 text-xs text-slate-400">{sub}</p>}
    </div>
  );
}

export function Row({
  label,
  children,
  strong,
}: {
  label: ReactNode;
  children: ReactNode;
  strong?: boolean;
}) {
  return (
    <div className="flex min-w-0 items-start justify-between gap-3 py-1.5 text-sm">
      <span className="min-w-0 flex-1 text-slate-500 [overflow-wrap:anywhere]">{label}</span>
      <div className={cn("min-w-0 max-w-[60%] text-right [overflow-wrap:anywhere]", strong && "font-semibold")}>
        {children}
      </div>
    </div>
  );
}
