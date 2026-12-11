// املأ القيم الأربع من Firebase Console > Project settings > Your apps > Android app
const fbApiKey = 'PUT_API_KEY';
const fbAppId = 'PUT_APP_ID';
const fbSenderId = 'PUT_SENDER_ID';
const fbProjectId = 'PUT_PROJECT_ID';

bool get fbConfigured =>
    ![fbApiKey, fbAppId, fbSenderId, fbProjectId].any((e) => e.startsWith('PUT_'));
