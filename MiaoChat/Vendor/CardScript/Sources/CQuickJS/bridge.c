#include "bridge.h"
#include "quickjs.h"
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + ts.tv_nsec;
}

static int expired(JSRuntime *rt, void *deadline) {
    (void)rt;
    return now_ns() >= *(const uint64_t *)deadline;
}

// Compile this closure before evaluating authored source. Keep the host boundary JSON-only.
static const char dispatch[] =
"(function () { const keys=Object.keys, own=Object.hasOwn, proto=Object.getPrototypeOf,"
" plain=Object.prototype, stringify=JSON.stringify, array=Array.isArray, finite=Number.isFinite;"
" function record(x){ return x!==null && typeof x==='object' && (proto(x)===plain || proto(x)===null); }"
" function valid(x,depth){if(depth>64) throw Error('JSON nesting limit');"
" if(x===null || typeof x==='string'||typeof x==='boolean'||finite(x))return;"
" if(!array(x)&&!record(x))throw Error('Non-JSON value');"
" for(const k of keys(x)) valid(x[k],depth+1);}"
" return function(p,s,a,c){ if(!record(p))throw Error('Expected program object');"
" const handlers=p.actions===undefined?{}:p.actions; if(!record(handlers))throw Error('Expected actions object');"
" const names=keys(handlers); for(const n of names)if(typeof handlers[n]!=='function')throw Error('Expected action function');"
" let values; if(a===null){values=p.derive===undefined?{}:p.derive(s);}else{"
" if(!own(handlers,a))throw Error('Unknown action');values=handlers[a](s,c);}"
" if(!record(values))throw Error('Expected JSON object result');valid(values,0);"
" return stringify({values,actions:names});};})()";

char *cs_evaluate(const char *source, const char *state, const char *action,
                  const char *context, size_t *out_len, char **error) {
    *out_len=0;
    *error=NULL;
    if(strlen(source)>65536 || strlen(state)>1048576 || strlen(context)>262144) {
        *error=strdup("Card program input exceeds limit");
        return NULL;
    }
    JSRuntime *rt=JS_NewRuntime();
    if(!rt) return NULL;
    JS_SetMemoryLimit(rt, 12*1024*1024);
    JS_SetMaxStackSize(rt, 256*1024);
    JS_SetCanBlock(rt, 0);
    uint64_t deadline=now_ns()+25000000ULL;
    JS_SetInterruptHandler(rt, expired, &deadline);
    JSContext *ctx=JS_NewContext(rt);
    char *output=NULL;
    if(ctx) {
        JSValue fn=JS_Eval(ctx,dispatch,sizeof(dispatch)-1,"card-runtime",JS_EVAL_TYPE_GLOBAL);
        JSValue args[4]={JS_UNDEFINED,JS_UNDEFINED,JS_UNDEFINED,JS_UNDEFINED};
        JSValue result=JS_UNDEFINED;
        size_t n=strlen(source);
        char *wrapped=malloc(n+5);
        if(wrapped && !JS_IsException(fn)) {
            wrapped[0]='('; memcpy(wrapped+1,source,n); memcpy(wrapped+n+1,"\n)",3);
            args[0]=JS_Eval(ctx,wrapped,n+3,"card-behavior",JS_EVAL_TYPE_GLOBAL|JS_EVAL_FLAG_STRICT);
            args[1]=JS_ParseJSON(ctx,state,strlen(state),"state");
            args[2]=action && *action ? JS_NewString(ctx,action) : JS_NULL;
            args[3]=JS_ParseJSON(ctx,context,strlen(context),"context");
            if(!JS_IsException(args[0]) && !JS_IsException(args[1]) && !JS_IsException(args[2]) && !JS_IsException(args[3]))
                result=JS_Call(ctx,fn,JS_UNDEFINED,4,args);
            if(JS_IsString(result) && !JS_IsJobPending(rt)) {
                size_t size=0;
                const char *str=JS_ToCStringLen(ctx,&size,result);
                if(str && size<=262144 && !expired(rt,&deadline)) {
                    output=strndup(str,size);
                    *out_len=size;
                }
                JS_FreeCString(ctx,str);
            }
        }
        free(wrapped);
        JS_FreeValue(ctx,result);
        for(int i=0;i<4;i++) JS_FreeValue(ctx,args[i]);
        JS_FreeValue(ctx,fn);
        JS_FreeContext(ctx);
    }
    if(!output) *error=strdup(expired(rt,&deadline)?"Card program timed out":"Invalid card program or resource limit exceeded");
    JS_FreeRuntime(rt);
    return output;
}
void cs_free(void *p){free(p);}
