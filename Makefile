# 중앙 사전 점검(12/22)·본 배포를 한 줄 명령으로. 환경은 ENV=precheck(기본) | prod
#   AWS_PROFILE=precheck make precheck-preflight
# 실행할 명령만 보려면 DRY_RUN=1 (AWS에 접속하지 않는다)
ENV ?= precheck
S := scripts/precheck
ARGS := --env $(ENV) $(if $(DRY_RUN),--dry-run,)

.PHONY: precheck-preflight precheck-bootstrap precheck-apply precheck-verify \
        precheck-permissions precheck-destroy precheck-leftovers precheck-dry-run precheck-v11

precheck-preflight:   ; bash $(S)/00_preflight.sh $(ARGS)
precheck-bootstrap:   ; bash $(S)/10_bootstrap.sh $(ARGS)
precheck-apply:       ; bash $(S)/20_apply.sh $(ARGS)
precheck-verify:      ; bash $(S)/30_verify.sh $(ARGS)
precheck-v11:         ; bash $(S)/v11_check.sh $(ARGS)
precheck-permissions: ; bash $(S)/80_permissions.sh $(ARGS)
precheck-destroy:     ; bash $(S)/90_destroy.sh $(ARGS)
precheck-leftovers:   ; bash $(S)/99_leftovers.sh $(ARGS)

# 모든 스크립트를 dry-run으로(CI도 같은 것을 돈다)
precheck-dry-run:
	@for f in $(S)/[0-9]*.sh; do echo "== $$f"; bash $$f --env $(ENV) --dry-run --yes || exit 1; done
	@echo "== $(S)/v11_check.sh"; bash $(S)/v11_check.sh --env $(ENV) --dry-run --yes
