// املأ القيم الأربع من Firconst fbApiKey = 'AIzaSyCe3ueHCbyhwbnveueBD7KO3-IwuACChHw';
const fbAppId = '1:1023149795039:android:585406ae55483aa3592b6a';
const fbSenderId = '1023149795039';
const fbProjectId = 'coins-2555d';

bool get fbConfigured =>
    ![fbApiKey, fbAppId, fbSenderId, fbProjectId].any((e) => e.startsWith('PUT_'));