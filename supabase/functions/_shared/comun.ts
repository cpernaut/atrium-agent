// Shared by the MT-1b functions (invitar, aceptar, recuperar). No Supabase
// import here, so it is tested without network (deno test).

/** Where the links in the mails point (the Streamlit app). */
export const APP_URL_POR_DEFECTO = "https://atrium-agent.streamlit.app";
export const REMITENTE_POR_DEFECTO = "Atrium Studio <invitaciones@atriumstudio.com.ar>";
/** Replies to the mails go here (the sender address has no mailbox). */
export const RESPONDER_A_POR_DEFECTO = "info@atriumstudio.com.ar";

/** Minimum password length (decided 6/12/2026); 72 is bcrypt's maximum. */
export const CLAVE_MINIMA = 8;
export const CLAVE_MAXIMA = 72;

export type Resultado = { data: unknown; error: { message: string } | null };

export function respuesta(status: number, cuerpo: Record<string, unknown>): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

export function error(status: number, mensaje: string): Response {
  return respuesta(status, { error: mensaje });
}

/** The error message for the user, or null if the password is fine. */
export function revisarClave(clave: unknown): string | null {
  if (typeof clave !== "string" || clave.length < CLAVE_MINIMA) {
    return `La contraseña tiene que tener al menos ${CLAVE_MINIMA} caracteres.`;
  }
  if (new TextEncoder().encode(clave).length > CLAVE_MAXIMA) {
    return `La contraseña puede tener como mucho ${CLAVE_MAXIMA} caracteres.`;
  }
  return null;
}

const MAIL = /^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$/;

export function normalizarMail(valor: unknown): string | null {
  if (typeof valor !== "string") return null;
  const mail = valor.trim().toLowerCase();
  return mail.length <= 254 && MAIL.test(mail) ? mail : null;
}

/** First row of an RPC result (functions that return a table give a list). */
export function primera<T>(data: unknown): T | null {
  if (Array.isArray(data)) return (data[0] as T) ?? null;
  return (data as T) ?? null;
}

export async function leerJson(req: Request): Promise<Record<string, unknown> | null> {
  try {
    const cuerpo = await req.json();
    return cuerpo && typeof cuerpo === "object" ? cuerpo as Record<string, unknown> : null;
  } catch {
    return null;
  }
}
