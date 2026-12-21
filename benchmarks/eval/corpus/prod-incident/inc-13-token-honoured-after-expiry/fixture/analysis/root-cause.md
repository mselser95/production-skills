# Root cause

Token validity was judged against each node's own clock. Node c ran 45 seconds behind, so it honoured tokens the issuer had already expired. Fix merged: validity is judged against the issuer's time, never the verifying node's. Uses on nodes with correct clocks were unaffected.
