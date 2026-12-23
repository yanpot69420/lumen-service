import { cn } from "@/lib/cn";

const SIZE = {
  "maskot-sapa": [560, 536],
  "maskot-tidur": [560, 587],
  "celengan-ayam": [560, 466],
  "kotak-part": [560, 486],
  "grafik": [560, 543],
  "teknisi": [960, 736],
} as const;

export type IllustrationName = keyof typeof SIZE;

/** Ilustrasi clay milik D&R. Hiasan saja kecuali diberi `alt`. */
export function Illustration({ name, className, alt = "" }: { name: IllustrationName; className?: string; alt?: string; }) {
  const [width, height] = SIZE[name];
  return <img src={`/clay/${name}.webp`} alt={alt} width={width} height={height} decoding="async" draggable={false} className={cn("pointer-events-none select-none object-contain", className)} />;
}
