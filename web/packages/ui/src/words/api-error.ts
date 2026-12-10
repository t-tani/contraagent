// A request to the monitor's API that got no JSON answer, in words: the URL and
// the cause (render time: msg()).
import type { ApiError } from '@contraagent/api';
import { msg, str } from '@lit/localize';

/** Why a request got no JSON answer: no response, a status that is not OK, or a body that is not JSON. */
function failureText({ failure, status, type }: ApiError): string {
  if (failure === 'network') return msg('network error, no response');
  if (failure === 'status') return msg(str`the response status is ${status}`);
  return type.includes('html') ? msg('the response is HTML, not JSON') : msg('the response is not JSON');
}

/** "No monitor API at http://host/api/runs: the response is HTML, not JSON". */
export function apiErrorLine(e: ApiError): string {
  const { url } = e;
  const why = failureText(e);
  return msg(str`No monitor API at ${url}: ${why}`);
}
